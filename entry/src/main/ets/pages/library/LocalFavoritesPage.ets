/**
 * 本地收藏页（独立表 local_favorites）。
 *
 * 与「收藏」页（FavoritesPage，站点 like 的本地镜像 / 在线列表）是**两套数据**：
 * 这里的条目只来自视频详情页动作区的「本地收藏」按钮，不随账号登录态、站点收藏状态变化。
 *
 * 交互：
 *  - 点卡片 → 打开视频详情（与内容库其它列表一致）；
 *  - 右侧「移除」胶囊 → 直接从本地表删除（不二次确认，删错可重新收藏）；
 *  - 顶栏「清空」→ AlertDialog 二次确认后清空整表；
 *  - 从详情页返回（可见性变化）自动刷新，刚收藏 / 取消收藏的条目会即时反映。
 */

import { LocalRepo } from '../../logic/db/LocalRepo';
import { describeError } from '../../logic/net/Errors';
import { LocalVideoRecord } from '../../core/model/Models';
import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { RouteParam, Router } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { AppTopBar, EmptyView, ErrorView, LoadingView } from '../../components/common/Widgets';
import { EmptyRefreshHeader, PullRefreshHeader } from '../../components/common/PullRefreshHeader';
import { notifyLibraryChanged } from '../../viewmodel/library/LibraryViewModel';

@Component
export struct LocalFavoritesPage {
  p: RouteParam = new RouteParam();

  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('systemDark') systemDark: boolean = false;
  /** 悬浮顶栏覆盖状态栏：列表首个 ListItem spacer = statusBarHeight + topBarHeight */
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  /** 底部留白：二级页无悬浮底栏，只需让开系统导航条 */
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  @State records: LocalVideoRecord[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State refreshStatus: RefreshStatus = RefreshStatus.Inactive;
  /**
   * 下拉位移（vp，Refresh.onOffsetChange 给出）：只给 PullRefreshHeader 判断「手势是否已开始」，
   * 不参与数据逻辑（位移 > 0 才让悬浮胶囊出现，静止时不会浮着一颗「下拉刷新」）。
   */
  @State refreshDragOffset: number = 0;
  @State hasLoaded: boolean = false;
  @State errorMessage: string = '';

  private disposed: boolean = false;
  private lastLoadedAt: number = 0;

  aboutToAppear(): void {
    this.load(false);
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  async load(refresh: boolean): Promise<void> {
    if (refresh) {
      this.refreshing = true;
    } else {
      this.loading = true;
    }
    this.errorMessage = '';
    try {
      const list: LocalVideoRecord[] = await LocalRepo.getInstance().listLocalFavoritesSorted();
      if (this.disposed) {
        return;
      }
      this.records = list;
      this.hasLoaded = true;
      this.lastLoadedAt = Date.now();
    } catch (e) {
      if (!this.disposed) {
        this.errorMessage = describeError(e as Error);
      }
    } finally {
      if (!this.disposed) {
        this.loading = false;
        this.refreshing = false;
      }
    }
  }

  /** 单条移除：直接删（不弹确认），并通知内容库计数刷新 */
  async removeOne(record: LocalVideoRecord): Promise<void> {
    try {
      await LocalRepo.getInstance().setLocalFavorite(record, false);
      if (this.disposed) {
        return;
      }
      const next: LocalVideoRecord[] = [];
      for (let i: number = 0; i < this.records.length; i++) {
        if (this.records[i].videoCode !== record.videoCode) {
          next.push(this.records[i]);
        }
      }
      this.records = next;
      notifyLibraryChanged();
      Toast.show('已移出本地收藏');
    } catch (e) {
      if (!this.disposed) {
        Toast.show('移除失败：' + describeError(e as Error));
      }
    }
  }

  /** 清空整表（二次确认） */
  confirmClear(): void {
    AlertDialog.show({
      title: '清空本地收藏',
      message: '本地收藏仅保存在本机，清空后无法恢复（不影响站点收藏）。',
      autoCancel: true,
      primaryButton: {
        value: '取消',
        action: () => {
        }
      },
      secondaryButton: {
        value: '清空',
        fontColor: Theme.colors().error,
        action: () => {
          this.clearAll();
        }
      }
    });
  }

  async clearAll(): Promise<void> {
    try {
      const repo: LocalRepo = LocalRepo.getInstance();
      for (let i: number = 0; i < this.records.length; i++) {
        await repo.setLocalFavorite(this.records[i], false);
      }
      if (this.disposed) {
        return;
      }
      this.records = [];
      notifyLibraryChanged();
      Toast.show('已清空本地收藏');
    } catch (e) {
      if (!this.disposed) {
        Toast.show('清空失败：' + describeError(e as Error));
      }
    }
  }

  /**
   * 单条卡片：左侧封面 116×66、右侧标题 / 分类·时间、右下「移除」胶囊。
   * 卡片自身不带水平 margin（左右 12 由 List 的 padding 提供），避免 width 100% + margin 溢出。
   */
  @Builder
  row(record: LocalVideoRecord) {
    Column() {
      Row() {
        Image(record.coverUrl)
          .width(116)
          .height(66)
          .objectFit(ImageFit.Cover)
          .borderRadius(Dimens.smallRadius)
          .backgroundColor(Theme.colors().surfaceVariant);

        Column() {
          Text(record.title)
            .fontSize(Dimens.bodySize)
            .fontColor(Theme.colors().textPrimary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%');

          Row() {
            Text(this.metaOf(record))
              .fontSize(Dimens.captionSize)
              .fontColor(Theme.colors().textHint)
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .layoutWeight(1);
            Text('移除')
              .fontSize(Dimens.captionSize)
              .fontColor(Theme.colors().primary)
              .padding({ left: 10, right: 10, top: 3, bottom: 3 })
              .borderRadius(999)
              .backgroundColor(Theme.colors().chipTint)
              .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
              .margin({ left: 8 })
              .onClick(() => {
                this.removeOne(record);
              });
          }
          .width('100%')
          .alignItems(VerticalAlign.Center)
          .margin({ top: 6 });
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        .margin({ left: 10 });
      }
      .width('100%')
      .alignItems(VerticalAlign.Top);
    }
    .width('100%')
    .padding(12)
    .borderRadius(Dimens.listRadius)
    .backgroundColor(Theme.colors().cardBg)
    .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.98 })
    .onClick(() => {
      Router.openVideo(record.videoCode);
    });
  }

  /** 元信息：分类 · 收藏时间（都没有时给一个占位空格，保持行高） */
  metaOf(record: LocalVideoRecord): string {
    const parts: string[] = [];
    if (record.genre.length > 0) {
      parts.push(record.genre);
    }
    if (record.addedAt > 0) {
      parts.push(this.formatDate(record.addedAt));
    }
    return parts.length > 0 ? parts.join(' · ') : ' ';
  }

  formatDate(ms: number): string {
    const d: Date = new Date(ms);
    const month: number = d.getMonth() + 1;
    const day: number = d.getDate();
    const monthText: string = month < 10 ? '0' + month : '' + month;
    const dayText: number = day;
    const dayStr: string = dayText < 10 ? '0' + dayText : '' + dayText;
    return d.getFullYear() + '-' + monthText + '-' + dayStr;
  }

  @Builder
  content() {
    if (this.loading) {
      Column() {
        LoadingView({ text: '正在读取本地收藏…' });
      }
      .width('100%')
      .layoutWeight(1);
    } else if (this.errorMessage.length > 0) {
      Column() {
        ErrorView({
          message: this.errorMessage,
          onRetry: () => {
            this.load(false);
          }
        });
      }
      .width('100%')
      .layoutWeight(1);
    } else if (this.records.length === 0) {
      Column() {
        EmptyView({ text: '还没有本地收藏', hint: '视频详情页动作区点「本地收藏」即可加入' });
      }
      .width('100%')
      .layoutWeight(1);
    } else {
      Refresh({ refreshing: $$this.refreshing, builder: EmptyRefreshHeader }) {
        List({ space: 8 }) {
          ListItem() {
            Row()
              .width('100%')
              .height(this.statusBarHeight + Dimens.topBarHeight);
          }

          ForEach(this.records, (record: LocalVideoRecord) => {
            ListItem() {
              this.row(record);
            }
          }, (record: LocalVideoRecord) => record.videoCode + '@' + record.addedAt)

          // 底部安全区：列表末尾的 spacer 项让出系统导航条（属于滚动内容，不缩短视口）。
          // 高度与其它内容库二级页统一为 navBarHeight + 16。
          ListItem() {
            Row()
              .width('100%')
              .height(this.navBarHeight + 16);
          }
        }
        .width('100%')
        .height('100%')
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .padding({ left: Dimens.pagePadding, right: Dimens.pagePadding })
      }
      .onRefreshing(() => {
        this.load(true);
      })
      .pullDownRatio(1)
      .refreshOffset(150)
      // 跟手位移写进 @State：PullRefreshHeader 用它判断手势是否已经开始（>0 才显示胶囊）
      .onOffsetChange((offset: number) => {
        this.refreshDragOffset = offset;
      })
      .onStateChange((state: RefreshStatus) => {
        this.refreshStatus = state;
      })
      .width('100%')
      .height('100%');
    }
  }

  build() {
    Stack({ alignContent: Alignment.TopStart }) {
      Column() {
        this.content();
      }
      .width('100%')
      .height('100%');

      PullRefreshHeader({
        status: this.refreshStatus,
        refreshing: this.refreshing,
        dragOffset: this.refreshDragOffset,
        topInset: this.statusBarHeight + Dimens.topBarHeight
      });

      AppTopBar({
        title: '本地收藏',
        showBack: true,
        actionText: this.records.length > 0 ? '清空' : '',
        onAction: () => {
          this.confirmClear();
        }
      });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent)
    .onVisibleAreaChange([0.0, 1.0], (isVisible: boolean, currentRatio: number) => {
      if (isVisible && this.hasLoaded && Date.now() - this.lastLoadedAt > 800) {
        this.load(true);
      }
    });
  }
}
