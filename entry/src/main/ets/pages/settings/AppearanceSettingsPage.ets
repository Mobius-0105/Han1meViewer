/**
 * 设置二级页：外观（从设置首页拆分出的「通用」+「外观」两个分组）。
 *
 * 内容与拆分前 SettingsPage 的 generalGroup() / appearanceGroup() 完全一致：
 *  - 通用：深色模式（跟随系统 / 浅色 / 深色）+ 主题色预设色块；
 *  - 外观：屏幕方向锁（跟随系统 / 锁定竖屏 / 锁定横屏）+ 隐藏首页轮播 + 沉浸材质底栏。
 *
 * 行为约定（与拆分前一致）：
 *  - 每个开关/选择立即持久化（AppSettings 内部 putSync + flush）；
 *  - 主题用 @StorageLink('themeMode') 驱动，主题色用 @StorageLink('themeColor') 驱动；
 *  - 屏幕方向切换立即对主窗口 setPreferredOrientation，失败只提示不回滚设置。
 */

import { common } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { AppSettings, applyScreenOrientationLock } from '../../logic/settings/AppSettings';
import { Material } from '../../common/Material';
import { Theme, Dimens } from '../../common/Theme';
import { RouteParam } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, RowDivider, SegmentRow, SwitchRow } from '../library/LibraryComponents';
import { THEME_LABELS, themeSelection } from '../../viewmodel/settings/SettingsViewModel';

/** 主题强调色预设（PuraPily 设置页观感：蓝 / 粉 / 绿 / 紫 / 橙） */
const THEME_COLOR_OPTIONS: string[] = ['#007DFF', '#FB7299', '#00B578', '#8A2BFF', '#FF8F1F'];

/** 屏幕方向锁分段选项（下标 0 = 跟随系统，1 = 锁定竖屏，2 = 锁定横屏） */
const SCREEN_ORIENTATION_LABELS: string[] = ['跟随系统', '锁定竖屏', '锁定横屏'];

/** AppSettings 屏幕方向锁值 → SegmentRow 下标（非法值按默认「跟随系统」显示） */
function screenOrientationSelection(lock: string): number {
  if (lock === 'portrait') {
    return 1;
  }
  if (lock === 'landscape') {
    return 2;
  }
  return 0;
}

@Component
export struct AppearanceSettingsPage {
  p: RouteParam = new RouteParam();

  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('themeColor') themeColor: string = '#007DFF';
  /** 系统深浅色（EntryAbility 写入）：跟随系统主题时，系统切换深浅色需要本页即时重绘 */
  @StorageLink('systemDark') systemDark: boolean = false;
  @StorageLink('useImmersiveMaterial') useImmersiveMaterial: boolean = true;
  /** 屏幕方向锁 'system'（跟随系统，默认）/ 'portrait'（锁竖屏）/ 'landscape'（锁横屏）；切换立即应用 */
  @StorageLink('screenOrientationLock') screenOrientationLock: string = 'system';
  /** 首页隐藏轮播卡片 */
  @StorageLink('homeBannerHidden') homeBannerHidden: boolean = false;
  /** 全屏窗口下底部导航条高度（EntryAbility 写入），用于内容底部留白 */
  @StorageLink('navBarHeight') navBarHeight: number = 0;
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;
  /** 主题色色块按下的弹簧缩放值（与 THEME_COLOR_OPTIONS 一一对应，整体重赋值触发动画） */
  @State colorScales: number[] = [1, 1, 1, 1, 1];

  private disposed: boolean = false;
  private pulseTimers: number[] = [];

  aboutToDisappear(): void {
    this.disposed = true;
    for (let i = 0; i < this.pulseTimers.length; i++) {
      clearTimeout(this.pulseTimers[i]);
    }
    this.pulseTimers = [];
  }

  // ---------------------------------------------------------------------------
  // 通用：主题 / 主题色
  // ---------------------------------------------------------------------------

  private onThemeSelect(index: number): void {
    const settings: AppSettings = AppSettings.getInstance();
    if (index === 1) {
      settings.setThemeMode('light');
    } else if (index === 2) {
      settings.setThemeMode('dark');
    } else {
      settings.setThemeMode('system');
    }
  }

  /** 当前主题色对应的中文名（用于分组行的右侧值） */
  private themeColorLabel(): string {
    if (this.themeColor === '#007DFF') {
      return '默认蓝';
    }
    if (this.themeColor === '#FB7299') {
      return '樱花粉';
    }
    if (this.themeColor === '#00B578') {
      return '青竹绿';
    }
    if (this.themeColor === '#8A2BFF') {
      return '丁香紫';
    }
    if (this.themeColor === '#FF8F1F') {
      return '暖橙';
    }
    return '自定义';
  }

  private onThemeColorSelect(color: string): void {
    if (color === this.themeColor) {
      return;
    }
    AppSettings.getInstance().setThemeColor(color);
    this.pulseThemeSwatch(THEME_COLOR_OPTIONS.indexOf(color));
    Toast.show('主题色已更新（部分页面重新进入后生效）');
  }

  /** 页面内容进入：淡入 + 轻微上移（Scroll 首次出现时播放） */
  private playEnterAnimation(): void {
    animateTo({ duration: 240, curve: Curve.Friction }, () => {
      this.contentOpacity = 1;
      this.contentOffsetY = 0;
    });
  }

  /** 主题色块选中反馈：1 → 1.12（80ms）→ 1（140ms 回弹），总时长 220ms */
  private pulseThemeSwatch(index: number): void {
    if (index < 0 || index >= this.colorScales.length) {
      return;
    }
    this.animateSwatchScale(index, 1.12, 80, Curve.EaseOut);
    const timer: number = setTimeout(() => {
      this.animateSwatchScale(index, 1, 140, Curve.Friction);
    }, 80);
    this.pulseTimers.push(timer);
  }

  private animateSwatchScale(index: number, scale: number, duration: number, curve: Curve): void {
    animateTo({ duration: duration, curve: curve }, () => {
      const next: number[] = this.colorScales.slice();
      next[index] = scale;
      this.colorScales = next;
    });
  }

  // ---------------------------------------------------------------------------
  // 外观：沉浸材质底栏
  // ---------------------------------------------------------------------------

  private onImmersiveMaterialToggle(value: boolean): void {
    if (!Material.supported()) {
      Toast.show('当前系统不支持沉浸材质（需要 HarmonyOS 7.0 / API 26）');
      return;
    }
    AppSettings.getInstance().setUseImmersiveMaterial(value);
    Toast.show(value ? '已开启沉浸材质底栏' : '已关闭，改用毛玻璃底栏');
  }

  // ---------------------------------------------------------------------------
  // 外观：屏幕方向锁（跟随系统 / 锁定竖屏 / 锁定横屏）
  // ---------------------------------------------------------------------------

  /**
   * 切换屏幕方向锁：
   *  1. 先写 AppSettings（Preferences 持久化 + AppStorage 同键镜像）；
   *  2. 立即对主窗口应用 setPreferredOrientation（system → AUTO_ROTATION_RESTRICTED，
   *     portrait → PORTRAIT，landscape → LANDSCAPE），失败只 Toast 提示、不回滚设置。
   * 锁定横屏后：播放页自动左右分栏、首页 / 搜索 / 内容库等网格横屏固定 4 列。
   */
  private onScreenOrientationSelect(index: number): void {
    const next: string = index === 1 ? 'portrait' : (index === 2 ? 'landscape' : 'system');
    AppSettings.getInstance().setScreenOrientationLock(next);
    this.applyOrientationLockNow();
    if (next === 'landscape') {
      Toast.show('已锁定横屏：播放页左右分栏，网格自动多列');
    } else if (next === 'portrait') {
      Toast.show('已锁定竖屏');
    } else {
      Toast.show('已恢复跟随系统方向');
    }
  }

  /** 立即把当前方向锁应用到主窗口（拿不到窗口 / 设备不支持时静默，不影响设置保存） */
  private async applyOrientationLockNow(): Promise<void> {
    const context: common.Context | undefined = this.getUIContext().getHostContext();
    if (context === undefined) {
      return;
    }
    try {
      const win: window.Window = await window.getLastWindow(context);
      await applyScreenOrientationLock(win, AppSettings.getInstance().getScreenOrientationLock());
    } catch (e) {
      // 部分设备 / 窗口模式不支持强制方向：设置已保存，下次启动继续生效
    }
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
  // 通用分组：深色模式 + 主题色
  // ---------------------------------------------------------------------------

  @Builder
  generalGroup() {
    GroupCard() {
      this.cardHeader($r('app.media.ic_settings'), '深色模式', '切换立即生效');

      Row() {
        SegmentRow({
          options: THEME_LABELS,
          selectedIndex: themeSelection(this.themeMode),
          onSelect: (index: number) => {
            this.onThemeSelect(index);
          }
        });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 6, bottom: 10 });

      RowDivider();

      this.cardHeader($r('app.media.ic_star'), '主题色', this.themeColorLabel());

      Row() {
        ForEach(THEME_COLOR_OPTIONS, (color: string, index: number) => {
          Stack({ alignContent: Alignment.Center }) {
            // 色块本体 28 圆
            Row()
              .width(28)
              .height(28)
              .borderRadius(14)
              .backgroundColor(color);
            // 内侧白/深色描边（与卡片同色，制造色块与选中圈之间的留白）
            Row()
              .width(34)
              .height(34)
              .borderRadius(17)
              .border({ width: 2, color: Theme.colors().cardBg });
            // 选中项 2vp 主色外圈
            Row()
              .width(40)
              .height(40)
              .borderRadius(20)
              .border({
                width: 2,
                color: this.themeColor === color ? color : Color.Transparent
              });
          }
          .width(44)
          .height(44)
          .scale({ x: this.colorScales[index], y: this.colorScales[index] })
          .margin({ right: 10 })
          .onClick(() => {
            this.onThemeColorSelect(color);
          });
        }, (color: string, index: number) => color + index);
        Blank();
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 4, bottom: 10 });
    }
  }

  // ---------------------------------------------------------------------------
  // 外观分组：屏幕方向锁 + 沉浸材质底栏 + 首页轮播说明
  // ---------------------------------------------------------------------------

  @Builder
  appearanceGroup() {
    GroupCard() {
      // 屏幕方向锁（PuraPily 风格）：跟随系统 / 锁定竖屏 / 锁定横屏。
      // 切换即写 AppSettings 并对主窗口 setPreferredOrientation；锁定横屏后播放页左右分栏、
      // 首页 / 搜索 / 内容库等网格横屏固定 4 列（竖屏按宽度 2~4 列），其它列表页保持单列。
      this.cardHeader($r('app.media.ic_fullscreen'), '屏幕方向', '切换立即生效');

      Row() {
        SegmentRow({
          options: SCREEN_ORIENTATION_LABELS,
          selectedIndex: screenOrientationSelection(this.screenOrientationLock),
          onSelect: (index: number) => {
            this.onScreenOrientationSelect(index);
          }
        });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 6, bottom: 10 });

      Text('锁定横屏后：视频详情页自动左右分栏（播放器 + 简介 / 评论 / 相关推荐），' +
        '首页 / 搜索 / 内容库等网格横屏固定 4 列（竖屏按宽度切分）；跟随系统则由设备方向决定。')
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textHint)
        .lineHeight(16)
        .width('100%')
        .padding({ left: 12, right: 12, top: 2, bottom: 12 });

      RowDivider();

      // 首页轮播：隐藏后分类行直接接在顶栏下方，不留占位
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_home'),
        title: '隐藏首页轮播',
        subtitle: '隐藏首页顶部的 16:9 轮播卡片，分类行直接上移',
        isOn: this.homeBannerHidden,
        onToggle: (value: boolean) => {
          AppSettings.getInstance().setHomeBannerHidden(value);
          Toast.show(value ? '已隐藏首页轮播' : '已显示首页轮播');
        }
      });

      RowDivider();

      // HarmonyOS 7.0（API 26）系统沉浸材质底栏开关：
      // 系统材质在某些系统版本/主题下可能显示异常（例如底栏透明），关闭后回退手写毛玻璃。
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_settings'),
        title: '沉浸材质底栏',
        subtitle: 'HarmonyOS 7.0 系统材质（' + Material.stateLabel() + '）；显示异常可关闭改用毛玻璃',
        isOn: this.useImmersiveMaterial && Material.supported(),
        onToggle: (value: boolean) => {
          this.onImmersiveMaterialToggle(value);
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

          GroupTitle({ text: '通用' });
          this.generalGroup();

          GroupTitle({ text: '外观' });
          this.appearanceGroup();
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
      AppTopBar({ title: '外观', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
