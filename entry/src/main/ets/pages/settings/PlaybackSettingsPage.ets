/**
 * 设置二级页：播放（从设置首页拆分出的「播放」分组）。
 *
 * 内容与拆分前 SettingsPage 的 playerGroup() 完全一致：
 *  - 默认清晰度（自动 / 1080P / 720P / 480P）、默认倍速（0.75x ~ 2.0x）；
 *  - 常显播放进度条、双击两侧快进 / 快退、竖滑切换全屏、长按倍速。
 *
 * 行为约定（与拆分前一致）：
 *  - 每个开关/选择立即持久化（AppSettings 内部 putSync + flush）；
 *  - AppStorage 同键镜像由 AppSettings 写入，播放器用 @StorageProp 即时刷新。
 */

import { AppSettings } from '../../logic/settings/AppSettings';
import { Theme, Dimens } from '../../common/Theme';
import { RouteParam } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, RowDivider, SegmentRow, SwitchRow } from '../library/LibraryComponents';
import {
  QUALITY_LABELS,
  SPEED_LABELS,
  qualityIndex,
  qualitySelection,
  speedSelection,
  speedValue
} from '../../viewmodel/settings/SettingsViewModel';

@Component
export struct PlaybackSettingsPage {
  p: RouteParam = new RouteParam();

  /** 默认清晰度（-1 = 自动） */
  @StorageLink('qualityIndex') qualitySetting: number = -1;
  @StorageLink('playerSpeed') playerSpeed: number = 1.0;
  /** 播放器底部常显细进度条（即时生效：InlinePlayer / VideoPage 都用 @StorageProp 读同一键） */
  @StorageLink('playerBottomProgress') playerBottomProgress: boolean = true;
  /** 双击左右两侧快进/快退（关闭后双击任意位置 = 播放/暂停） */
  @StorageLink('doubleTapSeekEnabled') doubleTapSeekEnabled: boolean = true;
  /** 中间竖滑切换全屏（上滑退出、下滑进入） */
  @StorageLink('swipeFullscreenEnabled') swipeFullscreenEnabled: boolean = true;
  /** 长按画面临时 2 倍速（按住 500ms 加速、松开恢复；关闭后长按不再加速） */
  @StorageLink('longPressSpeedEnabled') longPressSpeedEnabled: boolean = true;
  /** 全屏窗口下底部导航条高度（EntryAbility 写入），用于内容底部留白 */
  @StorageLink('navBarHeight') navBarHeight: number = 0;
  /** 系统深浅色（EntryAbility 写入）：跟随系统主题时，系统切换深浅色需要本页即时重绘 */
  @StorageLink('systemDark') systemDark: boolean = false;
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;

  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;

  // ---------------------------------------------------------------------------
  // 播放
  // ---------------------------------------------------------------------------

  private onQualitySelect(index: number): void {
    AppSettings.getInstance().setPlayerQualityIndex(qualityIndex(index));
    Toast.show('默认清晰度已更新');
  }

  private onSpeedSelect(index: number): void {
    AppSettings.getInstance().setPlayerSpeed(speedValue(index));
  }

  /** 常显播放进度条开关：写入 AppSettings（AppStorage 镜像 → 播放器 @StorageProp 即时刷新） */
  private onBottomProgressToggle(value: boolean): void {
    AppSettings.getInstance().setPlayerBottomProgress(value);
    Toast.show(value ? '已开启底部常显进度条' : '已关闭底部常显进度条');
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
  // 播放分组：默认清晰度 + 默认倍速 + 常显进度条 + 手势开关
  // ---------------------------------------------------------------------------

  @Builder
  playerGroup() {
    GroupCard() {
      this.cardHeader($r('app.media.ic_fullscreen'), '默认清晰度', '自动 = 站点最高');

      Row() {
        SegmentRow({
          options: QUALITY_LABELS,
          selectedIndex: qualitySelection(this.qualitySetting),
          onSelect: (index: number) => {
            this.onQualitySelect(index);
          }
        });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 6, bottom: 10 });

      RowDivider();

      this.cardHeader($r('app.media.ic_play'), '默认倍速', '播放器首帧生效');

      Row() {
        SegmentRow({
          options: SPEED_LABELS,
          selectedIndex: speedSelection(this.playerSpeed),
          onSelect: (index: number) => {
            this.onSpeedSelect(index);
          }
        });
      }
      .width('100%')
      .padding({ left: 12, right: 12, top: 6, bottom: 10 });

      Text('清晰度按站点源的顺序匹配；自动 = 使用站点第一个（最高）清晰度。')
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textHint)
        .lineHeight(16)
        .width('100%')
        .padding({ left: 12, right: 12, top: 2, bottom: 12 });

      RowDivider();

      // 播放器底部常显进度条：不随控制层自动隐藏而消失，任何方向 / 全屏状态下都能看到播放进度
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_play'),
        title: '常显播放进度条',
        subtitle: '在视频底部始终显示一条进度条',
        isOn: this.playerBottomProgress,
        onToggle: (value: boolean) => {
          this.onBottomProgressToggle(value);
        }
      });

      RowDivider();

      // 双击快进快退：关闭后双击任意位置 = 播放 / 暂停
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_play'),
        title: '双击两侧快进 / 快退',
        subtitle: '开启：双击左 / 右侧 ±10 秒；关闭：双击任意位置播放 / 暂停',
        isOn: this.doubleTapSeekEnabled,
        onToggle: (value: boolean) => {
          AppSettings.getInstance().setDoubleTapSeekEnabled(value);
          Toast.show(value ? '已开启双击快进 / 快退' : '已关闭双击快进 / 快退');
        }
      });

      RowDivider();

      // 竖滑全屏：中间 1/3 区域上滑退出、下滑进入
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_fullscreen'),
        title: '竖滑切换全屏',
        subtitle: '在画面中间上滑退出全屏、下滑进入全屏（左右两侧仍是亮度 / 音量）',
        isOn: this.swipeFullscreenEnabled,
        onToggle: (value: boolean) => {
          AppSettings.getInstance().setSwipeFullscreenEnabled(value);
          Toast.show(value ? '已开启竖滑切换全屏' : '已关闭竖滑切换全屏');
        }
      });

      RowDivider();

      // 长按倍速：按住画面 500ms 临时 2 倍速，松开恢复（关闭后长按不再加速）
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_play'),
        title: '长按倍速',
        subtitle: '按住画面 500ms 临时 2 倍速，松开恢复',
        isOn: this.longPressSpeedEnabled,
        onToggle: (value: boolean) => {
          AppSettings.getInstance().setLongPressSpeedEnabled(value);
          Toast.show(value ? '已开启长按倍速' : '已关闭长按倍速');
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

          GroupTitle({ text: '播放' });
          this.playerGroup();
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
      AppTopBar({ title: '播放', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
