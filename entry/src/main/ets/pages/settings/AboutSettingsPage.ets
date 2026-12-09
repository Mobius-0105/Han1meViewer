/**
 * 关于设置二级页（设置页拆分：原 SettingsPage 的「关于」分组）。
 *
 * 视觉规范与 SettingsPage 一致（独立页面）：
 *  - 根容器透明（壁纸透出），顶部悬浮顶栏 AppTopBar 覆盖在铺满整页的 Scroll 之上，
 *    内容顶部用 statusBarHeight + topBarHeight 的 spacer 让位，滚动时从顶栏下方经过；
 *  - 分组 = 13 号 textHint 组标题 GroupTitle + GroupCard 纯色卡片（圆角 24 + 1vp glassBorder，
 *    无阴影、无模糊），行间 0.5vp 发丝线，左右 padding 与原设置页一致（Dimens.pagePadding）。
 *
 * 逻辑约定（与原 SettingsPage 完全一致）：
 *  - 版本号运行时读安装包信息（versionName (versionCode)），不写死常量；
 *  - 检查更新请求期间整行禁用（enabled(false)）并显示「检查中…」，防止重复点击；
 *  - 新版本弹窗用 UIContext.showAlertDialog（全局 AlertDialog.show 在 API 26 已废弃），
 *    正文为 GitHub release body，按钮「去下载」走系统浏览器；
 *  - 开源许可证 / 免责声明用 AlertDialog.show 展示原文摘要，许可证全文走 Router.openWeb。
 */

import { bundleManager, common, Want } from '@kit.AbilityKit';
import { GITHUB_REPO_URL } from '../../core/util/Constants';
import { Theme, Dimens } from '../../common/Theme';
import { RouteParam, Router } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, NavRow, RowDivider } from '../library/LibraryComponents';
import {
  UPDATE_LATEST,
  UPDATE_NEW,
  UPDATE_PRIVATE,
  UpdateChecker,
  UpdateCheckResult
} from '../../logic/net/UpdateChecker';

/** 协议 / 许可证地址 */
const APACHE_LICENSE_URL: string = 'https://www.apache.org/licenses/LICENSE-2.0';

@Component
export struct AboutSettingsPage {
  p: RouteParam = new RouteParam();

  /** 状态栏高度：悬浮顶栏覆盖状态栏，内容顶部 spacer 用 statusBarHeight + topBarHeight */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 底部留白：二级页无悬浮底栏，只需让开系统导航条 */
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  /** 关于分区的版本号文本（运行时读 bundleManager，格式 versionName (versionCode)） */
  @State versionText: string = '…';
  /** 检查更新请求进行中：右侧显示「检查中…」并阻止重复点击 */
  @State checking: boolean = false;
  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;

  private disposed: boolean = false;

  aboutToAppear(): void {
    this.versionText = this.readVersionText();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  // ---------------------------------------------------------------------------
  // 数据
  // ---------------------------------------------------------------------------

  private abilityContext(): common.UIAbilityContext {
    return getContext(this) as common.UIAbilityContext;
  }

  /** 版本号文本：versionName (versionCode)，运行时读安装包信息，不写死常量 */
  private readVersionText(): string {
    try {
      const info: bundleManager.BundleInfo =
        bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      return info.versionName + ' (' + info.versionCode + ')';
    } catch (e) {
      // 读不到时退回占位符，不影响其它设置项
      return '未知版本';
    }
  }

  /**
   * 检查更新：请求 GitHub latest release，按结果分四种表现：
   *  - 有新版本 → 弹窗（标题带版本号、正文 release body、「去下载」/「稍后」）；
   *  - 已最新 → toast；
   *  - 404 → 仓库未公开；
   *  - 其它 → 通用失败提示。
   * 请求期间 checking=true，行右侧显示「检查中…」并禁止重复点击。
   */
  private async checkUpdate(): Promise<void> {
    if (this.checking) {
      return;
    }
    this.checking = true;
    try {
      const result: UpdateCheckResult = await UpdateChecker.checkLatest();
      if (this.disposed) {
        return;
      }
      if (result.status === UPDATE_NEW) {
        this.showUpdateDialog(result);
      } else if (result.status === UPDATE_LATEST) {
        Toast.show('已是最新版本');
      } else if (result.status === UPDATE_PRIVATE) {
        Toast.show('仓库未公开，无法检查更新');
      } else {
        Toast.show('检查更新失败，请稍后重试');
      }
    } finally {
      this.checking = false;
    }
  }

  /**
   * 新版本弹窗：用 UIContext.showAlertDialog（全局 AlertDialog.show 在 API 26 已废弃）。
   * 按钮用 buttons 数组（primaryButton/secondaryButton 同样已废弃），顺序：去下载 / 稍后。
   */
  private showUpdateDialog(info: UpdateCheckResult): void {
    this.getUIContext().showAlertDialog({
      title: '发现新版本 ' + info.version,
      message: info.body,
      buttons: [
        {
          value: '去下载',
          fontColor: Theme.colors().primary,
          action: () => {
            this.openExternalUrl(info.url);
          }
        },
        {
          value: '稍后',
          action: () => {
          }
        }
      ]
    });
  }

  /** 用系统浏览器打开链接；链接为空或拉起失败时只 toast，不抛到 UI 层 */
  private openExternalUrl(url: string): void {
    if (url.length === 0) {
      Toast.show('没有可用的下载地址');
      return;
    }
    const want: Want = {
      action: 'ohos.want.action.viewData',
      uri: url
    };
    try {
      this.abilityContext().startAbility(want).catch(() => {
        Toast.show('无法打开链接');
      });
    } catch (e) {
      Toast.show('无法打开链接');
    }
  }

  private showLicense(): void {
    AlertDialog.show({
      title: '开源许可证',
      message: '本应用以 Apache License 2.0 许可发布。\n\n' +
        '你可以自由使用、修改与分发，但需保留版权与许可声明；' +
        '本软件按“原样”提供，不附带任何明示或暗示的担保。',
      confirm: {
        value: '关闭',
        action: () => {
        }
      }
    });
  }

  private showDisclaimer(): void {
    AlertDialog.show({
      title: '免责声明',
      message: '本应用为 hanime1.me 的第三方客户端，仅用于技术研究与学习交流，' +
        '与站点无任何隶属或合作关系。\n\n' +
        '应用内可能包含仅限成年人浏览的内容（R18）。请确认您已年满 18 周岁，' +
        '并遵守所在地区法律法规，自行承担使用本应用产生的一切后果。',
      confirm: {
        value: '关闭',
        action: () => {
        }
      }
    });
  }

  /** 页面内容进入：淡入 + 轻微上移（Scroll 首次出现时播放） */
  private playEnterAnimation(): void {
    animateTo({ duration: 240, curve: Curve.Friction }, () => {
      this.contentOpacity = 1;
      this.contentOffsetY = 0;
    });
  }

  // ---------------------------------------------------------------------------
  // 关于分组
  // ---------------------------------------------------------------------------

  @Builder
  aboutGroup() {
    GroupCard() {
      NavRow({
        icon: $r('app.media.ic_settings'),
        title: '版本',
        subtitle: 'Han1meViewer（HarmonyOS 客户端）',
        valueText: this.versionText,
        showArrow: false,
        onTap: () => {
        }
      });
      RowDivider();
      // 检查更新：请求期间整行禁用，右侧显示进度文案；分组里只有检查中才出现该文案
      Row() {
        NavRow({
          icon: $r('app.media.ic_download'),
          title: '检查更新',
          subtitle: '从 GitHub Releases 获取最新版本',
          valueText: this.checking ? '检查中…' : '',
          showArrow: !this.checking,
          onTap: () => {
            this.checkUpdate();
          }
        });
      }
      .width('100%')
      .enabled(!this.checking);
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_share'),
        title: '上游项目（GitHub）',
        subtitle: '查看上游 Android 源码与许可证',
        onTap: () => {
          Router.openWeb(GITHUB_REPO_URL, 'Han1meViewer 上游项目');
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_star'),
        title: '开源许可证（Apache-2.0）',
        subtitle: '查看许可证说明',
        onTap: () => {
          this.showLicense();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_star'),
        title: '免责声明',
        subtitle: 'R18 内容提示与使用条款',
        onTap: () => {
          this.showDisclaimer();
        }
      });
      RowDivider();
      NavRow({
        showIcon: false,
        showArrow: false,
        title: '许可证原文',
        subtitle: '在浏览器中打开 Apache-2.0 全文',
        valueText: 'Apache-2.0',
        onTap: () => {
          Router.openWeb(APACHE_LICENSE_URL, 'Apache License 2.0');
        }
      });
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

          GroupTitle({ text: '关于' });
          this.aboutGroup();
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
      AppTopBar({ title: '关于', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
