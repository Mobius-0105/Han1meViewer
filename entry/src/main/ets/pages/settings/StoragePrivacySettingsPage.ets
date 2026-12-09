/**
 * 隐私与存储设置二级页（设置页拆分：原 SettingsPage 的「隐私」+「存储」分组）。
 *
 * 视觉规范与 SettingsPage 一致（独立页面）：
 *  - 根容器透明（壁纸透出），顶部悬浮顶栏 AppTopBar 覆盖在铺满整页的 Scroll 之上，
 *    内容顶部用 statusBarHeight + topBarHeight 的 spacer 让位，滚动时从顶栏下方经过；
 *  - 分组 = 13 号 textHint 组标题 GroupTitle + GroupCard 纯色卡片（圆角 24 + 1vp glassBorder，
 *    无阴影、无模糊），行间 0.5vp 发丝线，左右 padding 与原设置页一致（Dimens.pagePadding）。
 *
 * 逻辑约定（与原 SettingsPage 完全一致）：
 *  - 观看历史开关立即持久化（AppSettings 内部 putSync + flush），关闭后只停止写入新记录、
 *    已有记录仍保留；
 *  - 破坏性操作（清空本地观看历史 / 清空搜索历史 / 清空缓存目录）一律用 AlertDialog.show
 *    二次确认，危险操作文字用 error 色（NavRow danger）。
 */

import { common } from '@kit.AbilityKit';
import { AppSettings } from '../../logic/settings/AppSettings';
import { AppDb } from '../../logic/db/AppDb';
import { LocalRepo } from '../../logic/db/LocalRepo';
import { describeError } from '../../logic/net/Errors';
import { HistoryRecord } from '../../core/model/Models';
import { Theme, Dimens } from '../../common/Theme';
import { RouteParam } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar } from '../../components/common/Widgets';
import { GroupCard, GroupTitle, NavRow, RowDivider, SwitchRow } from '../library/LibraryComponents';
import { CacheManager } from '../../viewmodel/settings/CacheManager';
import { formatBytes } from '../../viewmodel/settings/SettingsViewModel';
import { notifyLibraryChanged } from '../../viewmodel/library/LibraryViewModel';

@Component
export struct StoragePrivacySettingsPage {
  p: RouteParam = new RouteParam();

  /** 状态栏高度：悬浮顶栏覆盖状态栏，内容顶部 spacer 用 statusBarHeight + topBarHeight */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 底部留白：二级页无悬浮底栏，只需让开系统导航条 */
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  @State watchHistoryEnabled: boolean = true;
  @State cacheSizeText: string = '…';
  @State historyCount: number = 0;
  /** 页面内容进入动画：opacity 0→1 + 垂直 10→0（animateTo 240ms Curve.Friction） */
  @State contentOpacity: number = 0;
  @State contentOffsetY: number = 10;

  private disposed: boolean = false;

  aboutToAppear(): void {
    const settings: AppSettings = AppSettings.getInstance();
    this.watchHistoryEnabled = settings.getWatchHistoryEnabled();
    this.refreshCacheSize();
    this.loadHistoryCount();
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

  private refreshCacheSize(): void {
    const bytes: number = CacheManager.sizeBytes(this.abilityContext());
    this.cacheSizeText = formatBytes(bytes);
  }

  async loadHistoryCount(): Promise<void> {
    try {
      const list: HistoryRecord[] = await LocalRepo.getInstance().listHistorySorted();
      if (this.disposed) {
        return;
      }
      this.historyCount = list.length;
    } catch (e) {
      // 本地库未就绪时忽略
    }
  }

  // ---------------------------------------------------------------------------
  // 隐私
  // ---------------------------------------------------------------------------

  private onWatchHistoryToggle(value: boolean): void {
    this.watchHistoryEnabled = value;
    AppSettings.getInstance().setWatchHistoryEnabled(value);
    Toast.show(value ? '已开启观看历史记录' : '已关闭观看历史记录（不再写入新记录）');
  }

  // ---------------------------------------------------------------------------
  // 存储：清空本地观看历史 / 搜索历史 / 缓存目录（均二次确认）
  // ---------------------------------------------------------------------------

  private confirmClearHistory(): void {
    AlertDialog.show({
      title: '清空本地观看历史',
      message: '将删除本机全部观看记录与播放进度，无法恢复。是否继续？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: Theme.colors().error,
        action: () => {
          this.clearHistory();
        }
      }
    });
  }

  async clearHistory(): Promise<void> {
    try {
      await LocalRepo.getInstance().clearHistory();
      if (this.disposed) {
        return;
      }
      this.historyCount = 0;
      notifyLibraryChanged();
      Toast.show('本地观看历史已清空');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
  }

  private confirmClearSearchHistory(): void {
    AlertDialog.show({
      title: '清空搜索历史',
      message: '将删除本机保存的全部搜索关键词，无法恢复。是否继续？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: Theme.colors().error,
        action: () => {
          this.clearSearchHistory();
        }
      }
    });
  }

  async clearSearchHistory(): Promise<void> {
    try {
      await AppDb.getInstance().clearSearchHistory();
      Toast.show('搜索历史已清空');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
  }

  private confirmClearCache(): void {
    AlertDialog.show({
      title: '清空缓存目录',
      message: '将删除应用缓存目录下的文件（登录状态、收藏、观看历史等数据不会丢失）。是否继续？',
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: Theme.colors().error,
        action: () => {
          this.clearCache();
        }
      }
    });
  }

  private clearCache(): void {
    try {
      CacheManager.clear(this.abilityContext());
      this.refreshCacheSize();
      Toast.show('缓存已清空');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
  }

  /** 页面内容进入：淡入 + 轻微上移（Scroll 首次出现时播放） */
  private playEnterAnimation(): void {
    animateTo({ duration: 240, curve: Curve.Friction }, () => {
      this.contentOpacity = 1;
      this.contentOffsetY = 0;
    });
  }

  // ---------------------------------------------------------------------------
  // 隐私分组
  // ---------------------------------------------------------------------------

  @Builder
  privacyGroup() {
    GroupCard() {
      SwitchRow({
        alignTop: true,
        icon: $r('app.media.ic_clock'),
        title: '记录观看历史',
        subtitle: '关闭后不再写入新的观看历史（已有记录仍保留）',
        isOn: this.watchHistoryEnabled,
        onToggle: (value: boolean) => {
          this.onWatchHistoryToggle(value);
        }
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 存储分组：危险操作文字用 error 色
  // ---------------------------------------------------------------------------

  @Builder
  storageGroup() {
    GroupCard() {
      NavRow({
        icon: $r('app.media.ic_clock'),
        title: '清空本地观看历史',
        subtitle: '当前共 ' + this.historyCount + ' 条记录',
        danger: true,
        onTap: () => {
          this.confirmClearHistory();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_search'),
        title: '清空搜索历史',
        subtitle: '删除本机保存的搜索关键词',
        danger: true,
        onTap: () => {
          this.confirmClearSearchHistory();
        }
      });
      RowDivider();
      NavRow({
        icon: $r('app.media.ic_download'),
        title: '清空缓存目录',
        subtitle: '当前缓存 ' + this.cacheSizeText,
        danger: true,
        onTap: () => {
          this.confirmClearCache();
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

          GroupTitle({ text: '隐私' });
          this.privacyGroup();

          GroupTitle({ text: '存储' });
          this.storageGroup();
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
      AppTopBar({ title: '隐私与存储', showBack: true });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
