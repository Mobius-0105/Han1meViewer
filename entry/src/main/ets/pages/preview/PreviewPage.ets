/**
 * 里番新番页。
 *
 * 数据源：站点已把「新番预告」迁到搜索的分类筛选 —— `search?page=1&genre=新番預告`，
 * 旧的 `GET /previews/{yyyyMM}` 路由现在对匿名请求直接返回 404（原版也改了实现，见上游
 * NetworkRepo.getHanimePreviewFromSearch 的注释「网站已把新番预告迁移到 search?genre=」）。
 * 因此这里按 genre 搜索取列表，不再按月翻页 —— 与安卓当前实现一致。
 *
 * 卡片：16:9 封面 + 标题 + 厂牌（currentArtist）· 上架时间；点击进详情页。
 */

import { HanimeApi } from '../../logic/net/HanimeApi';
import { describeError } from '../../logic/net/Errors';
import { HanimeInfo, SearchPage, SearchRequest } from '../../core/model/Models';
import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { RouteParam, Router } from '../../common/Router';
import { AppTopBar, EmptyView, ErrorView, LoadingView } from '../../components/common/Widgets';
import { EmptyRefreshHeader, PullRefreshHeader } from '../../components/common/PullRefreshHeader';

/** 新番预告的分类名（站点 genre 值，繁体，必须逐字一致） */
const PREVIEW_GENRE: string = '新番預告';

@Component
export struct PreviewPage {
  p: RouteParam = new RouteParam();

  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('systemDark') systemDark: boolean = false;
  @StorageProp('statusBarHeight') statusBarHeight: number = 0;
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  @State items: HanimeInfo[] = [];
  @State loading: boolean = true;
  @State refreshing: boolean = false;
  @State refreshStatus: RefreshStatus = RefreshStatus.Inactive;
  @State errorMessage: string = '';

  private api: HanimeApi = HanimeApi.getInstance();
  private disposed: boolean = false;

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
    // ArkTS 里空数组字面量放进对象字面量容易产生类型推断争议，这里显式声明
    const noTags: string[] = [];
    const noBrands: string[] = [];
    const request: SearchRequest = {
      page: 1,
      query: '',
      genre: PREVIEW_GENRE,
      sort: '',
      broad: false,
      date: '',
      duration: '',
      tags: noTags,
      brands: noBrands
    };
    try {
      const page: SearchPage = await this.api.search(request);
      if (this.disposed) {
        return;
      }
      this.items = page.list;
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

  /** 卡片副标题：厂牌 · 上架时间（都没有时给一个占位空格，保持行高） */
  private metaOf(item: HanimeInfo): string {
    const parts: string[] = [];
    if (item.currentArtist.length > 0) {
      parts.push(item.currentArtist);
    }
    if (item.uploadTime.length > 0) {
      parts.push(item.uploadTime);
    }
    return parts.length > 0 ? parts.join(' · ') : ' ';
  }

  @Builder
  itemCard(item: HanimeInfo) {
    Column() {
      Row() {
        Image(item.coverUrl)
          .width(112)
          .height(63)
          .borderRadius(Dimens.smallRadius)
          .objectFit(ImageFit.Cover)
          .backgroundColor(Theme.colors().surfaceVariant);
        Column() {
          Text(item.title)
            .fontSize(Dimens.bodySize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().textPrimary)
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%');
          Text(this.metaOf(item))
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().textHint)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%')
            .margin({ top: 6 });
          if (item.genre.length > 0) {
            Text(item.genre)
              .fontSize(11)
              .fontColor(Theme.colors().primary)
              .padding({ left: 8, right: 8, top: 2, bottom: 2 })
              .borderRadius(999)
              .backgroundColor(Theme.colors().chipTint)
              .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
              .margin({ top: 6 });
          }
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
      Router.openVideo(item.videoCode);
    });
  }

  @Builder
  content() {
    if (this.loading) {
      Column() {
        LoadingView({ text: '正在读取新番列表…' });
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
    } else if (this.items.length === 0) {
      List() {
        ListItem() {
          Row()
            .width('100%')
            .height(this.statusBarHeight + Dimens.topBarHeight);
        }
        ListItem() {
          Column() {
            EmptyView({ text: '暂时没有新番预告', hint: '下拉刷新试试，或稍后再来看' });
          }
          .width('100%')
          .height(360);
        }
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off);
    } else {
      List({ space: 10 }) {
        ListItem() {
          Row()
            .width('100%')
            .height(this.statusBarHeight + Dimens.topBarHeight);
        }

        ForEach(this.items, (item: HanimeInfo) => {
          ListItem() {
            this.itemCard(item);
          }
        }, (item: HanimeInfo) => 'pv_' + item.videoCode)

        ListItem() {
          Row()
            .width('100%')
            .height(24 + this.navBarHeight);
        }
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring)
      .padding({ left: Dimens.pagePadding, right: Dimens.pagePadding });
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
        topInset: this.statusBarHeight + Dimens.topBarHeight
      });

      AppTopBar({
        title: '里番新番',
        showBack: true
      });
    }
    .width('100%')
    .height('100%')
    .backgroundColor(Color.Transparent);
  }
}
