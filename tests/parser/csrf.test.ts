/**
 * CSRF token 提取测试（HanimeApi.fetchCsrfToken 的 HTML 解析入口）。
 *
 * 对应上游「每次页面解析都拿最新 csrfToken」的语义：
 *  - 有表单时优先 `input[name=_token].value`；
 *  - 没有表单时回退 `meta[name=csrf-token].content`（2026 快照里未登录首页只有 meta 带 token）；
 *  - 空 HTML / 无 token（Cloudflare 挑战页等）返回空串，由调用方回退 XSRF-TOKEN cookie。
 */

import { test } from 'node:test';
import * as assert from 'node:assert/strict';

import { extractCsrfTokenFromHtml } from '../../entry/src/main/ets/core/parser/HanimeParser';
import { readFixture } from './fixtures';

test('CSRF：优先取 input[name=_token] 的 value（高于 meta）', () => {
  const html: string = '<html><head><meta name="csrf-token" content="META-TOKEN"></head>' +
    '<body><form><input type="hidden" name="_token" value="FORM-TOKEN"></form></body></html>';
  assert.equal(extractCsrfTokenFromHtml(html), 'FORM-TOKEN');
});

test('CSRF：没有表单时回退 meta[name=csrf-token] 的 content', () => {
  const html: string = '<html><head><meta name="csrf-token" content="META-ONLY"></head>' +
    '<body><p>首页正文</p></body></html>';
  assert.equal(extractCsrfTokenFromHtml(html), 'META-ONLY');
});

test('CSRF：空 HTML / 无 token 页面返回空串（不抛异常）', () => {
  assert.equal(extractCsrfTokenFromHtml(''), '');
  assert.equal(extractCsrfTokenFromHtml('   '), '');
  assert.equal(
    extractCsrfTokenFromHtml('<html><body><h1>403 Forbidden</h1></body></html>'),
    ''
  );
  assert.equal(
    extractCsrfTokenFromHtml('<html><body><input name="_token" value=""></body></html>'),
    ''
  );
});

test('CSRF：属性顺序 / 单引号写法也能解析（正则快速路径）', () => {
  // value 写在 name 前面、单引号：快速路径仍应取到 value
  assert.equal(extractCsrfTokenFromHtml("<input value='ORDER-TOKEN' name='_token'>"),
    'ORDER-TOKEN');
  // content 写在 name 前面、单引号：快速路径仍应取到 content
  assert.equal(extractCsrfTokenFromHtml("<meta content='META-ORDER' name='csrf-token'>"),
    'META-ORDER');
});

test('CSRF：真实首页快照只有 meta token 也能取到', () => {
  const token: string = extractCsrfTokenFromHtml(readFixture('home.html'));
  assert.equal(token, '6E88DUswtGaPnt9Rx15IZ2oOesnUAaRP3qCknlg6');
});

test('CSRF：合成详情页快照同时有 meta 与 input 时取 input', () => {
  // 该 fixture 的 meta 是 SYNTH-CSRF-META、hidden input 是 SYNTH-CSRF-TOKEN
  assert.equal(extractCsrfTokenFromHtml(readFixture('watch_synthetic_hanime.html')), 'SYNTH-CSRF-TOKEN');
});
