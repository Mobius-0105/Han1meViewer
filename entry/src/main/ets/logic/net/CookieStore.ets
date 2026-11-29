/**
 * Cookie 持久化（ArkTS）。
 *
 * 对应 Android 侧的 HCookieJar + Preferences.loginCookie/cloudFlareCookie：
 * - 自动保存站点/Cloudflare 下发的 cookie（含 cf_clearance），按 host 分组持久化到 preferences；
 * - 支持登录时手动整串导入 cookie（形如 `a=1; b=2`）；
 * - 请求前按 URL 的 host/path 拼接 Cookie 请求头。
 *
 * 使用方式：Application/EntryAbility 启动时调用一次 `await CookieStore.getInstance().init(ctx)`，
 * 之后 HttpClient 会自动读写。初始化完成前的请求不会带 cookie（但不会崩溃）。
 *
 * 纯逻辑（Set-Cookie 解析、host/path 匹配）在 core/util/CookieHeader.ts，本文件只负责
 * 存储结构 + @kit.ArkData preferences I/O。
 */

import { preferences } from '@kit.ArkData';
import { BASE_URL_OPTIONS } from '../../core/util/Constants';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  ParsedSetCookie,
  parseSetCookie,
  parseCookieString,
  buildCookieHeader,
  serializeCookies,
  deserializeCookies,
  hostOfUrl,
  pathOfUrl
} from '../../core/util/CookieHeader';

const PREF_NAME: string = 'hanime_cookie_store';
const KEY_HOSTS: string = 'hosts';
const KEY_LOGIN: string = 'login_cookie';
/** 无法确定 domain 时的兜底分组 */
const DEFAULT_BUCKET: string = 'default';
/**
 * Cloudflare 会话类 cookie：**必须按 host 隔离**，不能跨镜像域名复用。
 * cf_clearance 绑定具体主机，跨站发送无效，还可能直接触发 CF 拦截页。
 */
const PER_HOST_COOKIE_PREFIXES: string[] = ['cf_', '__cf', '_cfuvid'];

/** 站点镜像域名（同一套后端的多个入口域名）：它们之间共享登录 cookie */
function mirrorHosts(): string[] {
  const hosts: string[] = [];
  for (let i: number = 0; i < BASE_URL_OPTIONS.length; i++) {
    let rest: string = BASE_URL_OPTIONS[i];
    const scheme: number = rest.indexOf('://');
    if (scheme >= 0) {
      rest = rest.substring(scheme + 3);
    }
    const slash: number = rest.indexOf('/');
    if (slash >= 0) {
      rest = rest.substring(0, slash);
    }
    const colon: number = rest.indexOf(':');
    if (colon >= 0) {
      rest = rest.substring(0, colon);
    }
    const host: string = rest.trim().toLowerCase();
    if (host.length > 0 && hosts.indexOf(host) < 0) {
      hosts.push(host);
    }
  }
  return hosts;
}

/** 该 host 是否属于站点镜像组 */
function isMirrorHost(host: string): boolean {
  const hosts: string[] = mirrorHosts();
  return hosts.indexOf(host) >= 0;
}

/**
 * 镜像组的规范 host（第一个镜像域名）。
 * 非镜像域名原样返回 —— 换站点后是否「掉登录」的关键就在这一步：
 * 站点 cookie 的 domain 是具体域名（hanime1.me），换到 hanimeone.me 后
 * domainMatches 失败、请求不再带 cookie，站点就认为未登录。
 */
function canonicalMirrorHost(host: string): string {
  const hosts: string[] = mirrorHosts();
  if (hosts.length === 0) {
    return host;
  }
  return hosts.indexOf(host) >= 0 ? hosts[0] : host;
}

/** Cloudflare 会话 cookie 按 host 隔离 */
function isPerHostCookie(name: string): boolean {
  const lower: string = name.toLowerCase();
  for (let i: number = 0; i < PER_HOST_COOKIE_PREFIXES.length; i++) {
    if (lower.startsWith(PER_HOST_COOKIE_PREFIXES[i])) {
      return true;
    }
  }
  return false;
}
const LOG_DOMAIN: number = 0x0001;
const TAG: string = 'CookieStore';

export class CookieStore {
  private static instance: CookieStore | null = null;

  private prefs: preferences.Preferences | null = null;
  private initialized: boolean = false;
  /** host（已规范化，不含前导点）→ 该 host 下保存的 cookie 列表 */
  private hostCookies: Map<string, ParsedSetCookie[]> = new Map<string, ParsedSetCookie[]>();
  /** 手动导入/密码登录保存的 cookie（domain 为空 → 对所有 host 发送） */
  private loginCookies: ParsedSetCookie[] = [];
  private loginCookieRaw: string = '';

  private constructor() {
  }

  static getInstance(): CookieStore {
    let instance: CookieStore | null = CookieStore.instance;
    if (instance === null) {
      instance = new CookieStore();
      CookieStore.instance = instance;
    }
    return instance;
  }

  /**
   * 从 preferences 读取持久化 cookie。重复调用直接返回。
   * 必须在发起任何网络请求前调用一次（EntryAbility.onCreate 即可）。
   */
  async init(ctx: common.UIAbilityContext): Promise<void> {
    if (this.initialized) {
      return;
    }
    try {
      const store: preferences.Preferences = await preferences.getPreferences(ctx, PREF_NAME);
      this.prefs = store;

      const hostsJson: string = await this.readString(store, KEY_HOSTS, '');
      this.loadHostCookies(hostsJson);

      const loginRaw: string = await this.readString(store, KEY_LOGIN, '');
      this.loginCookieRaw = loginRaw;
      this.loginCookies = parseCookieString(loginRaw);
      this.initialized = true;
    } catch (rawError) {
      const error: BusinessError = rawError as BusinessError;
      // preferences 打不开不应该导致 App 起不来：退化为纯内存 cookie
      hilog.error(LOG_DOMAIN, TAG, 'init failed: %{public}s', this.messageOf(error));
    }
  }

  /**
   * 返回该 URL 应携带的 Cookie 请求头值，无则 ''。
   * 已过期 / host 不匹配 / path 不匹配的 cookie 会被过滤。
   */
  getCookieHeader(url: string): string {
    const cookies: ParsedSetCookie[] = this.collectCookies();
    if (cookies.length === 0) {
      return '';
    }
    const host: string = hostOfUrl(url);
    const path: string = pathOfUrl(url);
    // 镜像域名共享登录 cookie：把「属于镜像组的 cookie.domain」和「请求 host」都归一到同一个
    // 规范 host 之后再匹配，这样在 hanime1.me 登录、自动切到 hanimeone.me 后仍然是登录态。
    // Cloudflare 会话 cookie 例外（cf_clearance 绑定具体 host，跨站发送无效）。
    const canonical: string = canonicalMirrorHost(host);
    if (canonical === host) {
      return buildCookieHeader(cookies, host, path, Date.now());
    }
    const normalized: ParsedSetCookie[] = [];
    for (let i: number = 0; i < cookies.length; i++) {
      const cookie: ParsedSetCookie = cookies[i];
      if (isPerHostCookie(cookie.name) || !isMirrorHost(cookie.domain)) {
        normalized.push(cookie);
        continue;
      }
      const copy: ParsedSetCookie = {
        name: cookie.name,
        value: cookie.value,
        domain: canonical,
        path: cookie.path,
        expiresAt: cookie.expiresAt
      };
      normalized.push(copy);
    }
    return buildCookieHeader(normalized, canonical, path, Date.now());
  }

  /**
   * 解析 Set-Cookie 头（可能多条）并持久化。
   * @param url 发起请求的 URL（用于缺省 Domain/Path）
   * @param setCookieValues 单条 Set-Cookie 的值数组（header 里可能是数组也可能是字符串）
   */
  saveFromResponse(url: string, setCookieValues: string[]): void {
    if (setCookieValues.length === 0) {
      return;
    }
    const requestHost: string = hostOfUrl(url);
    let changed: boolean = false;
    for (let i = 0; i < setCookieValues.length; i++) {
      const parsed: ParsedSetCookie | null = parseSetCookie(setCookieValues[i], requestHost);
      if (parsed === null) {
        continue;
      }
      const bucketKey: string = this.bucketKeyOf(parsed, requestHost);
      this.mergeCookie(bucketKey, parsed);
      changed = true;
    }
    if (changed) {
      this.persistHosts();
    }
  }

  /**
   * 保存已经解析好的 cookie（HttpClient 从 `HttpResponse.cookies`
   * 的 curl 风格列表解析出来的那部分，包含 cf_clearance 等全部 Set-Cookie）。
   */
  saveParsedCookies(cookies: ParsedSetCookie[]): void {
    if (cookies.length === 0) {
      return;
    }
    for (let i = 0; i < cookies.length; i++) {
      const cookie: ParsedSetCookie = cookies[i];
      const bucketKey: string = this.bucketKeyOf(cookie, '');
      this.mergeCookie(bucketKey, cookie);
    }
    this.persistHosts();
  }

  /**
   * 导入一份 `a=1; b=2` 形式的 Cookie 头，并按指定 URL 的 host 落库。
   *
   * 用途：把 WebView 侧（网页登录 / Cloudflare 验证页）拿到的会话同步进网络层，
   * 尤其是 cf_clearance。与 setCookieString 的区别：这里**按 host 分组**保存
   * （domain = 该 host），不会被当成"对所有主机发送"的手动 cookie。
   */
  importCookieHeader(url: string, header: string): void {
    const raw: string = header.trim();
    if (raw.length === 0) {
      return;
    }
    const host: string = hostOfUrl(url);
    if (host.length === 0) {
      return;
    }
    const pairs: string[] = raw.split(';');
    let changed: boolean = false;
    for (let i: number = 0; i < pairs.length; i++) {
      const pair: string = pairs[i].trim();
      const eq: number = pair.indexOf('=');
      if (eq <= 0) {
        continue;
      }
      const name: string = pair.substring(0, eq).trim();
      const value: string = pair.substring(eq + 1).trim();
      if (name.length === 0) {
        continue;
      }
      const cookie: ParsedSetCookie = {
        name: name,
        value: value,
        domain: host,
        path: '/',
        expiresAt: 0
      };
      this.mergeCookie(host, cookie);
      changed = true;
    }
    if (changed) {
      this.persistHosts();
    }
  }

  /** 手动设置（登录/粘贴 cookie 用），字符串形如 "a=1; b=2" */
  setCookieString(raw: string): void {
    this.loginCookieRaw = raw.trim();
    this.loginCookies = parseCookieString(this.loginCookieRaw);
    const store: preferences.Preferences | null = this.prefs;
    if (store !== null) {
      this.writeString(store, KEY_LOGIN, this.loginCookieRaw);
    }
  }

  /** 当前手动保存的登录 cookie 整串；未登录返回 '' */
  getCookieString(): string {
    if (this.loginCookieRaw.length > 0) {
      return this.loginCookieRaw;
    }
    if (this.loginCookies.length === 0) {
      return '';
    }
    const parts: string[] = [];
    for (let i = 0; i < this.loginCookies.length; i++) {
      const cookie: ParsedSetCookie = this.loginCookies[i];
      parts.push(cookie.name + '=' + cookie.value);
    }
    return parts.join('; ');
  }

  /** 是否保存了"登录 cookie"（ResponseGuard 用它区分 404 语义、判断登录态） */
  hasLoginCookie(): boolean {
    return this.loginCookies.length > 0;
  }

  /**
   * 只清掉 Cloudflare 的会话 cookie（cf_clearance / __cf_bm / cf_chl_* …）。
   *
   * 为什么需要：cf_clearance 与「User-Agent + IP」绑定。用户改了 UA 之后，
   * 手里这张通行证对 CF 来说就是废票，继续发反而更容易被判成异常客户端，
   * 于是每次请求都被质询。改 UA 时把这些清掉，让 CF 重新签发一次，通常一次就能过。
   * 登录态（Laravel session）不动。
   */
  clearCloudflareCookies(): void {
    let changed: boolean = false;
    const keys: string[] = [];
    this.hostCookies.forEach((value: ParsedSetCookie[], key: string) => {
      keys.push(key);
    });
    for (let i: number = 0; i < keys.length; i++) {
      const key: string = keys[i];
      const bucket: ParsedSetCookie[] | undefined = this.hostCookies.get(key);
      if (bucket === undefined) {
        continue;
      }
      const kept: ParsedSetCookie[] = [];
      for (let j: number = 0; j < bucket.length; j++) {
        if (isPerHostCookie(bucket[j].name)) {
          changed = true;
          continue;
        }
        kept.push(bucket[j]);
      }
      this.hostCookies.set(key, kept);
    }
    if (changed) {
      this.persistHosts();
    }
  }

  /** 清空所有 cookie（内存 + preferences）。退出登录时调用。 */
  clear(): void {
    this.hostCookies.clear();
    this.loginCookies = [];
    this.loginCookieRaw = '';
    const store: preferences.Preferences | null = this.prefs;
    if (store !== null) {
      this.writeString(store, KEY_HOSTS, '{}');
      this.writeString(store, KEY_LOGIN, '');
    }
  }

  // ---------------------------------------------------------------------------
  // 内部实现
  // ---------------------------------------------------------------------------

  /** 收集所有分组里的 cookie + 手动 cookie（过期过滤交给 buildCookieHeader） */
  private collectCookies(): ParsedSetCookie[] {
    const result: ParsedSetCookie[] = [];
    this.hostCookies.forEach((bucket: ParsedSetCookie[]): void => {
      for (let i = 0; i < bucket.length; i++) {
        result.push(bucket[i]);
      }
    });
    for (let i = 0; i < this.loginCookies.length; i++) {
      result.push(this.loginCookies[i]);
    }
    return result;
  }

  private bucketKeyOf(cookie: ParsedSetCookie, requestHost: string): string {
    if (cookie.domain.length > 0) {
      return cookie.domain;
    }
    if (requestHost.length > 0) {
      return requestHost;
    }
    return DEFAULT_BUCKET;
  }

  /** 同名同 path 覆盖；Max-Age<=0 的删除型 Set-Cookie 直接从分组里移除 */
  private mergeCookie(bucketKey: string, cookie: ParsedSetCookie): void {
    let bucket: ParsedSetCookie[] | undefined = this.hostCookies.get(bucketKey);
    if (bucket === undefined) {
      bucket = [];
    }
    const now: number = Date.now();
    const expired: boolean = cookie.expiresAt > 0 && cookie.expiresAt <= now;
    const next: ParsedSetCookie[] = [];
    for (let i = 0; i < bucket.length; i++) {
      const existing: ParsedSetCookie = bucket[i];
      if (existing.name === cookie.name && existing.path === cookie.path) {
        continue;
      }
      if (existing.expiresAt > 0 && existing.expiresAt <= now) {
        continue;
      }
      next.push(existing);
    }
    if (!expired) {
      next.push(cookie);
    }
    this.hostCookies.set(bucketKey, next);
  }

  private loadHostCookies(json: string): void {
    this.hostCookies.clear();
    if (json.trim().length === 0) {
      return;
    }
    let parsed: Record<string, Object>;
    try {
      parsed = JSON.parse(json) as Record<string, Object>;
    } catch (rawError) {
      // 持久化数据损坏时按空的处理，不要影响正常使用
      return;
    }
    const hosts: string[] = Object.keys(parsed);
    for (let i = 0; i < hosts.length; i++) {
      const host: string = hosts[i];
      const cookiesValue: Object = parsed[host];
      if (typeof cookiesValue !== 'string') {
        continue;
      }
      const cookies: ParsedSetCookie[] = deserializeCookies(cookiesValue);
      if (cookies.length > 0) {
        this.hostCookies.set(host, cookies);
      }
    }
  }

  private buildHostsJson(): string {
    const now: number = Date.now();
    const record: Record<string, string> = {};
    this.hostCookies.forEach((bucket: ParsedSetCookie[], host: string): void => {
      const alive: ParsedSetCookie[] = [];
      for (let i = 0; i < bucket.length; i++) {
        const cookie: ParsedSetCookie = bucket[i];
        if (cookie.expiresAt > 0 && cookie.expiresAt <= now) {
          continue;
        }
        alive.push(cookie);
      }
      if (alive.length > 0) {
        record[host] = serializeCookies(alive);
      }
    });
    return JSON.stringify(record);
  }

  private persistHosts(): void {
    const store: preferences.Preferences | null = this.prefs;
    if (store === null) {
      return;
    }
    this.writeString(store, KEY_HOSTS, this.buildHostsJson());
  }

  private async readString(store: preferences.Preferences, key: string, fallback: string): Promise<string> {
    const value: string = await store.get(key, fallback) as string;
    return typeof value === 'string' ? value : fallback;
  }

  private writeString(store: preferences.Preferences, key: string, value: string): void {
    store.put(key, value).then((): void => {
      store.flush().catch((error: BusinessError): void => {
        hilog.error(LOG_DOMAIN, TAG, 'flush %{public}s failed: %{public}s', key, this.messageOf(error));
      });
    }).catch((error: BusinessError): void => {
      hilog.error(LOG_DOMAIN, TAG, 'put %{public}s failed: %{public}s', key, this.messageOf(error));
    });
  }

  private messageOf(error: Error): string {
    return error.message.length > 0 ? error.message : 'unknown error';
  }
}
