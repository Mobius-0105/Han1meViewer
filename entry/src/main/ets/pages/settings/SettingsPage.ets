/**
 * 设置首页（分类入口）：从 1200+ 行的单页设置拆出二级页后的根页。
 *
 * 本页只保留页面骨架（悬浮顶栏「设置」+ 背景 + 返回）和 5 个分类入口，
 * 不再内联任何分组实现，也不再出现任何 Switch / Segment 开关：
 *  - 外观   → AppearanceSettingsPage（深色模式 / 主题色 / 屏幕方向 / 沉浸材质）；
 *  - 播放   → PlaybackSettingsPage（默认清晰度 / 倍速 / 手势开关 / 常显进度条）；
 *  - 网络   → NetworkSettingsPage（站点域名 / UA / 备用 CDN / DNS / DoH）；
 *  - 隐私与存储 → StoragePrivacySettingsPage（观看历史 / 清空历史 / 清空缓存）；
 *  - 关于   → AboutSettingsPage（版本 / 检查更新 / 开源许可 / GitHub）。
 *
 * 视觉规范（参考 docs/UI_STYLE.md）：根容器透明（壁纸透出）、顶部悬浮 AppTopBar、
 * 内容在 Stack 里铺满整页、滚动时从顶栏下方经过；入口行统一用 GroupCard + NavRow。
 */

import { Dimens } from '../../common/Theme';
import { RouteParam, Router } from '../../common/Router';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, NavRow, RowDivider } from '../library/LibraryComponents';

@Component
export struct SettingsPage {
  p: RouteParam = new RouteParam();

  /** 全屏窗口下底部导航条高度（EntryAbility 写入），用于内容底部留白 */
  @StorageLink('navBarHeight') navBarHeight: number = 0;
  /** 系统深浅色（EntryAbility 写入）：跟随系统主题时，系统切换深浅色需要本页即时重绘 */
  @StorageLink('systemDark') systemDark: boolean = false;
  /** 状态栏高度：悬浮顶栏覆盖状态栏，内容顶部 spacer 用 statusBarHeight + topBarHeight */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;

  /** 页面内容进入：淡入 + 轻微上移（Scroll 首次出现时播放） */
  private playEnterAnimation(): void {
    animateTo({ duration: 240, curve: Curve.Friction }, () => {
      this.contentOpacity = 1;
      this.contentOffsetY = 0;
    });
  }

  // ---------------------------------------------------------------------------
  // 分类入口
  // ---------------------------------------------------------------------------

  @Builder
  categoryEntries() {
    GroupCard() {
      NavRow({
        icon: $r('app.media.ic_settings'),
        title: '外观',
        subtitle: '深色模式 / 主题色 / 屏幕方向',
        onTap: () => {
          Router.openSettingsAppearance();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_play'),
        title: '播放',
        subtitle: '默认清晰度 / 倍速 / 手势开关 / 常显进度条',
        onTap: () => {
          Router.openSettingsPlayback();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_globe'),
        title: '网络',
        subtitle: '站点域名 / User-Agent / 备用 CDN / DNS / DoH',
        onTap: () => {
          Router.openSettingsNetwork();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_clock'),
        title: '隐私与存储',
        subtitle: '观看历史记录 / 清空历史 / 清理缓存',
        onTap: () => {
          Router.openSettingsStorage();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_star'),
        title: '关于',
        subtitle: '版本 / 检查更新 / 开源许可 / GitHub',
        onTap: () => {
          Router.openSettingsAbout();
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
          // 顶栏让位 spacer：随内容一起滚走（Bika 式悬浮顶栏的关键）
          Row()
            .width('100%')
            .height(this.statusBarHeight + Dimens.topBarHeight);

          GroupTitle({ text: '设置分类' });
          this.categoryEntries();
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

      // 悬浮覆盖层：渐变模糊顶栏 + 沉浸材质圆钮
      AppTopBar({ title: '设置', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
