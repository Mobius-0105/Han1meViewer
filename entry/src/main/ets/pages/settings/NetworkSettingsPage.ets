/**
 * 网络设置二级页（设置页拆分：原 SettingsPage 的「网络」+「内置DNS映射」分组）。
 *
 * 视觉规范与 SettingsPage 一致（独立页面）：
 *  - 根容器透明（壁纸透出），顶部悬浮顶栏 AppTopBar 覆盖在铺满整页的 Scroll 之上，
 *    内容顶部用 statusBarHeight + topBarHeight 的 spacer 让位，滚动时从顶栏下方经过；
 *  - 分组 = 13 号 textHint 组标题 GroupTitle + GroupCard 纯色卡片（圆角 24 + 1vp glassBorder，
 *    无阴影、无模糊），行间 0.5vp 发丝线，左右 padding 与原设置页一致（Dimens.pagePadding）。
 *
 * 逻辑约定（与原 SettingsPage 完全一致）：
 *  - 站点域名 / UA / 备用 CDN / DNS 配置改动后必须调用 NetworkConfigurator.apply()
 *    （内置 HanimeApi.configure），并提示「重新加载」才会用新配置请求；
 *  - 内置 Hosts 与 DoH 互斥：开启其中一个会自动关闭另一个（applyDnsRules 内部处理规则切换）；
 *  - UA 保存前校验非空，另有「恢复默认」把 UA 改回 DEFAULT_USER_AGENT。
 */

import { AppSettings } from '../../logic/settings/AppSettings';
import {
  BASE_URL_OPTIONS,
  DEFAULT_BASE_URL,
  DEFAULT_USER_AGENT
} from '../../core/util/Constants';
import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { RouteParam } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, NavRow, RowDivider, SegmentRow, SwitchRow } from '../library/LibraryComponents';
import {
  DOH_PRESET_CUSTOM,
  DOH_PRESETS,
  applyDnsRules,
  customHostsSummary,
  dohSummary,
  resolveHost,
  siteHosts,
  validateCustomHosts
} from '../../logic/net/NetworkDns';
import { NetworkConfigurator } from '../../viewmodel/settings/SettingsViewModel';

/** 设置页输入框圆角（比分组卡 24 小，保持输入框独立的圆角观感；不随分组卡圆角放大而变） */
const SETTINGS_INPUT_RADIUS: number = 14;

@Component
export struct NetworkSettingsPage {
  p: RouteParam = new RouteParam();

  @StorageLink('baseUrl') baseUrl: string = DEFAULT_BASE_URL;
  @StorageLink('backupCdn') backupCdn: boolean = false;
  /** 状态栏高度：悬浮顶栏覆盖状态栏，内容顶部 spacer 用 statusBarHeight + topBarHeight */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 底部留白：二级页无悬浮底栏，只需让开系统导航条 */
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  @State uaDraft: string = '';
  // 内置 DNS 映射（对齐原版网络设置页的「内置DNS映射」分组）
  @State useBuiltInHosts: boolean = false;
  @State customHostsDraft: string = '';
  @State customHostsSaved: string = '';
  @State useDoH: boolean = false;
  @State dohPresetIndex: number = 0;
  @State dohCustomUrlDraft: string = '';
  /** 解析测试结果文案（空 = 还没测） */
  @State dnsTestText: string = '';
  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;

  private disposed: boolean = false;

  aboutToAppear(): void {
    const settings: AppSettings = AppSettings.getInstance();
    this.uaDraft = settings.getUserAgent();
    this.useBuiltInHosts = settings.getUseBuiltInHosts();
    this.customHostsSaved = settings.getCustomHosts();
    this.customHostsDraft = this.customHostsSaved;
    this.useDoH = settings.getUseDoH();
    this.dohPresetIndex = this.presetIndexOf(settings.getDohPreset());
    this.dohCustomUrlDraft = settings.getDohCustomUrl();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  // ---------------------------------------------------------------------------
  // 网络：站点域名 / 备用 CDN / 自定义 UA
  // ---------------------------------------------------------------------------

  private onBaseUrlSelect(url: string): void {
    if (url === this.baseUrl) {
      return;
    }
    const settings: AppSettings = AppSettings.getInstance();
    settings.setBaseUrl(url);
    NetworkConfigurator.apply();
    Toast.show('站点已切换，请重新加载首页');
  }

  private saveUserAgent(): void {
    const ua: string = this.uaDraft.trim();
    if (ua.length === 0) {
      Toast.show('User-Agent 不能为空；如需恢复默认请点“恢复默认”');
      return;
    }
    AppSettings.getInstance().setUserAgent(ua);
    this.uaDraft = AppSettings.getInstance().getUserAgent();
    NetworkConfigurator.apply();
    Toast.show('User-Agent 已保存，请重新加载页面');
  }

  /**
   * 恢复默认 UA = 切回「跟随系统浏览器」模式：
   * 这里不再写死 Android Chrome 字符串，而是取默认 UA 常量，
   * 让网络层与系统浏览器的 UA 保持一致（CF 对 UA/引擎不匹配的客户端会直接 blocked）。
   */
  private resetUserAgent(): void {
    AppSettings.getInstance().setUserAgent(DEFAULT_USER_AGENT);
    this.uaDraft = AppSettings.getInstance().getUserAgent();
    NetworkConfigurator.apply();
    Toast.show('已恢复默认 User-Agent');
  }

  private onBackupCdnToggle(value: boolean): void {
    AppSettings.getInstance().setBackupCdn(value);
    NetworkConfigurator.apply();
    Toast.show(value ? '已开启备用媒体 CDN，请重新加载视频' : '已关闭备用媒体 CDN');
  }

  // ---------------------------------------------------------------------------
  // 内置 DNS 映射（应用内置 Hosts + DoH，对齐原版 NetworkSettingsScreen）
  // ---------------------------------------------------------------------------

  /** DoH 预设 key → SegmentRow 下标（找不到时回退第一个） */
  private presetIndexOf(key: string): number {
    for (let i: number = 0; i < DOH_PRESETS.length; i++) {
      if (DOH_PRESETS[i].key === key) {
        return i;
      }
    }
    return key === DOH_PRESET_CUSTOM ? DOH_PRESETS.length : 0;
  }

  /** 预设下标 → key（最后一个下标是「自定义」） */
  private presetKeyOf(index: number): string {
    if (index >= DOH_PRESETS.length) {
      return DOH_PRESET_CUSTOM;
    }
    return DOH_PRESETS[index].key;
  }

  private presetLabels(): string[] {
    const labels: string[] = [];
    for (let i: number = 0; i < DOH_PRESETS.length; i++) {
      labels.push(DOH_PRESETS[i].title);
    }
    labels.push('自定义');
    return labels;
  }

  private async onUseBuiltInHostsToggle(value: boolean): Promise<void> {
    const settings: AppSettings = AppSettings.getInstance();
    settings.setUseBuiltInHosts(value);
    this.useBuiltInHosts = value;
    // 互斥：开了 Hosts 会顺手关掉 DoH，界面同步
    this.useDoH = settings.getUseDoH();
    await applyDnsRules();
    Toast.show(value ? '已启用内置 Hosts' : '已关闭内置 Hosts');
  }

  private async saveCustomHosts(): Promise<void> {
    const errors: string[] = validateCustomHosts(this.customHostsDraft);
    if (errors.length > 0) {
      Toast.show(errors[0]);
      return;
    }
    const settings: AppSettings = AppSettings.getInstance();
    const value: string = this.customHostsDraft.trim();
    settings.setCustomHosts(value);
    this.customHostsSaved = value;
    if (settings.getUseBuiltInHosts()) {
      await applyDnsRules();
    }
    Toast.show(value.length > 0 ? '自定义 Hosts 已保存' : '已清空自定义 Hosts（使用内置 IP）');
  }

  private async onUseDoHToggle(value: boolean): Promise<void> {
    const settings: AppSettings = AppSettings.getInstance();
    settings.setUseDoH(value);
    this.useDoH = value;
    // 互斥：开 DoH 会关掉内置 Hosts，需要把已注册的 hosts 规则撤掉
    this.useBuiltInHosts = settings.getUseBuiltInHosts();
    await applyDnsRules();
    Toast.show(value ? '已启用 DoH' : '已关闭 DoH');
  }

  private onDohPresetSelect(index: number): void {
    this.dohPresetIndex = index;
    AppSettings.getInstance().setDohPreset(this.presetKeyOf(index));
  }

  private saveDohCustomUrl(): void {
    AppSettings.getInstance().setDohCustomUrl(this.dohCustomUrlDraft.trim());
    Toast.show('自定义 DoH URL 已保存');
  }

  /** 解析测试：走系统解析（会命中已注册的内置 Hosts 规则），用来验证是否真的生效 */
  private async testResolve(): Promise<void> {
    const hosts: string[] = siteHosts();
    if (hosts.length === 0) {
      this.dnsTestText = '没有可用站点域名';
      return;
    }
    this.dnsTestText = '解析中…';
    const host: string = hosts[0];
    const ips: string[] = await resolveHost(host);
    if (this.disposed) {
      return;
    }
    this.dnsTestText = ips.length > 0 ? (host + ' → ' + ips.join(', ')) : (host + ' 解析失败');
  }

  /** 页面内容进入：淡入 + 轻微上移（Scroll 首次出现时播放） */
  private playEnterAnimation(): void {
    animateTo({ duration: 240, curve: Curve.Friction }, () => {
      this.contentOpacity = 1;
      this.contentOffsetY = 0;
    });
  }

  // ---------------------------------------------------------------------------
  // 卡片内的小节标题行（图标块 + 标题 + 右侧辅助说明）
  // ---------------------------------------------------------------------------

  @Builder
  cardHeader(icon: Resource, title: string, trailing: string) {
    Row() {
      Row() {
        Image(icon)
          .width(18)
          .height(18)
          .fillColor(Theme.colors().primary);
      }
      .width(30)
      .height(30)
      .borderRadius(10)
      .justifyContent(FlexAlign.Center)
      .backgroundColor(Theme.colors().primaryContainer)
      .margin({ right: 12 });

      Text(title)
        .fontSize(Dimens.bodySize)
        .fontColor(Theme.colors().textPrimary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1);

      if (trailing.length > 0) {
        Text(trailing)
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textHint)
          .maxLines(1);
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 2 });
  }

  // ---------------------------------------------------------------------------
  // 网络分组：站点域名 + 备用 CDN + 自定义 UA
  // ---------------------------------------------------------------------------

  @Builder
  networkGroup() {
    GroupCard() {
      this.cardHeader($r('app.media.ic_home'), '站点域名', '切换后需重新加载');

      ForEach(BASE_URL_OPTIONS, (url: string) => {
        Column() {
          NavRow({
            showIcon: false,
            showArrow: false,
            title: url,
            subtitle: url === DEFAULT_BASE_URL ? '默认站点' : '备用站点',
            valueText: url === this.baseUrl ? '✓ 当前' : '',
            onTap: () => {
              this.onBaseUrlSelect(url);
            }
          });
          RowDivider();
        }
        .width('100%');
      }, (url: string) => url)

      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_download'),
        title: '备用媒体 CDN',
        subtitle: '直连 vdownload.hembed.com 失败时改用 cdn77 备用源',
        isOn: this.backupCdn,
        onToggle: (value: boolean) => {
          this.onBackupCdnToggle(value);
        }
      });

      RowDivider();

      this.cardHeader($r('app.media.ic_login'), '自定义 User-Agent', '修改后需保存');

      TextInput({ text: $$this.uaDraft, placeholder: DEFAULT_USER_AGENT })
        .fontSize(Dimens.bodySize)
        .fontColor(Theme.colors().textPrimary)
        .placeholderColor(Theme.colors().textHint)
        .height(44)
        .backgroundColor(Theme.colors().chipTint)
        .borderRadius(SETTINGS_INPUT_RADIUS)
        .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
        .margin({ left: 12, right: 12, top: 6 })
        .onChange((value: string) => {
          this.uaDraft = value;
        });

      Row() {
        Button('恢复默认')
          .fontSize(Dimens.bodySize)
          .height(44)
          .layoutWeight(1)
          .backgroundColor(Theme.colors().chipTint)
          .fontColor(Theme.colors().textPrimary)
          .borderRadius(999)
          .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
          .onClick(() => {
            this.resetUserAgent();
          });
        Button('保存')
          .fontSize(Dimens.bodySize)
          .height(44)
          .layoutWeight(1)
          .margin({ left: 10 })
          .backgroundColor(Theme.colors().primary)
          .fontColor(Theme.colors().onPrimary)
          .borderRadius(999)
          .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
          .onClick(() => {
            this.saveUserAgent();
          });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 10, bottom: 6 });

      Text('默认 UA 与 Android 版一致；部分站点校验 UA，请谨慎修改。')
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textHint)
        .lineHeight(16)
        .width('100%')
        .padding({ left: 12, right: 12, top: 4, bottom: 12 });
    }
  }

  // ---------------------------------------------------------------------------
  // 内置 DNS 映射分组
  // ---------------------------------------------------------------------------

  /**
   * 内置 DNS 映射分组，对齐安卓原版「内置DNS映射」，布局按设置页卡片规范重排：
   *  - 一张卡两段：内置 Hosts / DoH，段与段之间一条发丝线，不再重复两次 cardHeader；
   *  - 输入框与保存按钮同一行（输入框 layoutWeight 撑开、按钮定宽），不再上下堆成两层；
   *  - 辅助说明统一走 caption + textHint，排在输入框下方，右侧放操作按钮。
   * 两个开关互斥：打开一个会自动关掉另一个（原版 doh_conflict_message 的行为）。
   */
  @Builder
  dnsGroup() {
    GroupCard() {
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_login'),
        title: '使用内置 Hosts',
        subtitle: '自定义 IP 优先；留空则用内置 Cloudflare IP 列表',
        isOn: this.useBuiltInHosts,
        onToggle: (value: boolean) => {
          this.onUseBuiltInHostsToggle(value);
        }
      });

      Column() {
        Row({ space: 8 }) {
          TextInput({ text: $$this.customHostsDraft, placeholder: '自定义 IP，逗号分隔：1.2.3.4,5.6.7.8' })
            .fontSize(Dimens.bodySize)
            .fontColor(Theme.colors().textPrimary)
            .placeholderColor(Theme.colors().textHint)
            .height(40)
            .layoutWeight(1)
            .backgroundColor(Theme.colors().chipTint)
            .borderRadius(SETTINGS_INPUT_RADIUS)
            .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
            .onChange((value: string) => {
              this.customHostsDraft = value;
            });
          Button('保存')
            .fontSize(Dimens.captionSize)
            .height(40)
            .width(64)
            .backgroundColor(Theme.colors().primary)
            .fontColor(Theme.colors().onPrimary)
            .borderRadius(SETTINGS_INPUT_RADIUS)
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
            .onClick(() => {
              this.saveCustomHosts();
            });
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        Text('当前：' + customHostsSummary())
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textHint)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .width('100%')
          .margin({ top: 6 });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 12 })
      .alignItems(HorizontalAlign.Start);

      RowDivider();

      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_settings'),
        title: '使用 DoH',
        subtitle: '当前：' + dohSummary(),
        isOn: this.useDoH,
        onToggle: (value: boolean) => {
          this.onUseDoHToggle(value);
        }
      });

      Column({ space: 8 }) {
        SegmentRow({
          options: this.presetLabels(),
          selectedIndex: this.dohPresetIndex,
          onSelect: (index: number) => {
            this.onDohPresetSelect(index);
          }
        });

        if (this.dohPresetIndex >= DOH_PRESETS.length) {
          Row({ space: 8 }) {
            TextInput({ text: $$this.dohCustomUrlDraft, placeholder: 'https://example.com/dns-query' })
              .fontSize(Dimens.bodySize)
              .fontColor(Theme.colors().textPrimary)
              .placeholderColor(Theme.colors().textHint)
              .height(40)
              .layoutWeight(1)
              .backgroundColor(Theme.colors().chipTint)
              .borderRadius(SETTINGS_INPUT_RADIUS)
              .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
              .onChange((value: string) => {
                this.dohCustomUrlDraft = value;
              });
            Button('保存')
              .fontSize(Dimens.captionSize)
              .height(40)
              .width(64)
              .backgroundColor(Theme.colors().primary)
              .fontColor(Theme.colors().onPrimary)
              .borderRadius(SETTINGS_INPUT_RADIUS)
              .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
              .onClick(() => {
                this.saveDohCustomUrl();
              });
          }
          .width('100%')
          .alignItems(VerticalAlign.Center);
        }

        Row({ space: 8 }) {
          Text(this.dnsTestText.length > 0 ? this.dnsTestText : '解析结果会显示在这里')
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().textHint)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          Button('测试解析')
            .fontSize(Dimens.captionSize)
            .height(34)
            .padding({ left: 14, right: 14 })
            .backgroundColor(Theme.colors().chipTint)
            .fontColor(Theme.colors().textPrimary)
            .borderRadius(999)
            .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
            .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.97 })
            .onClick(() => {
              this.testResolve();
            });
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 12 })
      .alignItems(HorizontalAlign.Start);

      // 卡片说明（原第一行的标题副文案，按要求移到底部）：解释这一组是干什么的、两者互斥
      Text('内置 Hosts 把站点域名直接解析到指定 IP，绕过被污染的 DNS；DoH 则用加密 DNS 解析。' +
        '两者互斥，开启其中一个会自动关闭另一个。')
        .fontSize(Dimens.captionSize)
        .lineHeight(17)
        .fontColor(Theme.colors().textHint)
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 12 });
    }
  }

  build() {
    // 悬浮顶栏：Scroll 铺满整页并在顶部用 spacer 让出状态栏 + 顶栏高度，
    // 滚动时内容从悬浮的渐变模糊顶栏下方经过；AppTopBar 作为 Stack 覆盖层最后绘制。
    Stack({ alignContent: Alignment.TopStart }) {
      Scroll() {
        Column() {
          // 顶栏让位 spacer：随内容一起滚走（悬浮顶栏的关键）
          Row()
            .width('100%')
            .height(this.statusBarHeight + Dimens.topBarHeight);

          GroupTitle({ text: '网络' });
          this.networkGroup();

          GroupTitle({ text: '内置DNS映射' });
          this.dnsGroup();
        }
        .width('100%')
        .padding({
          left: Dimens.pagePadding,
          right: Dimens.pagePadding,
          top: 4,
          bottom: 24 + this.navBarHeight
        });
      }
      .width('100%')
      .height('100%')
      .opacity(this.contentOpacity)
      .translate({ y: this.contentOffsetY })
      // Scroll 的 align 默认是 Center：内容不足一屏时会被垂直居中。这里显式贴顶，
      // 让设置项目从悬浮顶栏下方开始排列。
      .align(Alignment.TopStart)
      .onAppear(() => {
        this.playEnterAnimation();
      })
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);

      // 悬浮覆盖层：渐变模糊顶栏 + 沉浸材质返回圆钮
      AppTopBar({ title: '网络', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
