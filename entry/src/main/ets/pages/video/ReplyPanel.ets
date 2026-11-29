/**
 * 回复二级面板：点击评论卡片上的「查看更多回复（N）」后弹出。
 *
 * 为什么单独做一个面板而不是在列表里就地展开：
 *  - 就地展开会把长评论卡越撑越高，翻页时要滚很久才能越过一条热评；
 *  - 面板里可以独立滚动、独立加载，回复多（几十条）也不会把主列表的节点数量撑爆。
 *
 * 数据：面板自己按评论 id 调 `getReplies`（与 CommentItemView 内部用的是同一个接口），
 * 因此打开面板时总是最新的一份，不依赖父组件缓存。
 */

import { HanimeApi } from '../../logic/net/HanimeApi';
import { describeError } from '../../logic/net/Errors';
import { VideoComment, VideoComments, emptyVideoComment } from '../../core/model/Models';
import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { GlassCapsule } from '../../components/common/GlassCapsule';

@Component
export struct ReplyPanel {
  /** 被回复的那条主评论（面板标题与原文用它的数据） */
  comment: VideoComment = emptyVideoComment();
  onClose: () => void = () => {
  };
  /** 面板高度（由父页面按窗口高度给，视觉上是一个大号底部/居中面板） */
  panelHeight: number = 520;

  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('systemDark') systemDark: boolean = false;

  @State replies: VideoComment[] = [];
  @State loading: boolean = true;
  @State errorMessage: string = '';

  private api: HanimeApi = HanimeApi.getInstance();
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  /** 站点回复接口需要的评论 id：优先 id，未登录时 id 可能是 -1，退回 post.foreignId */
  private replyId(): string {
    if (this.comment.id.length > 0 && this.comment.id !== '-1') {
      return this.comment.id;
    }
    return this.comment.post.foreignId;
  }

  async load(): Promise<void> {
    if (this.disposed) {
      return;
    }
    const id: string = this.replyId();
    if (id.length === 0) {
      this.loading = false;
      this.errorMessage = '缺少评论 id，请在网页端登录后再查看回复';
      return;
    }
    this.loading = true;
    this.errorMessage = '';
    try {
      const page: VideoComments = await this.api.getReplies(id);
      if (!this.disposed) {
        this.replies = page.comments;
      }
    } catch (e) {
      if (!this.disposed) {
        this.errorMessage = describeError(e as Error);
      }
    } finally {
      if (!this.disposed) {
        this.loading = false;
      }
    }
  }

  /** 单条回复：头像 + 昵称 / 时间 / 正文（与列表里的子回复同一套观感） */
  @Builder
  replyRow(reply: VideoComment) {
    Row() {
      Image(reply.avatar)
        .width(26)
        .height(26)
        .borderRadius(13)
        .objectFit(ImageFit.Cover)
        .backgroundColor(Theme.colors().surfaceVariant)
        .border({ width: 1, color: Theme.colors().glassBorder });
      Column() {
        Row() {
          Text(reply.username.length > 0 ? reply.username : '匿名')
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
          if (reply.date.length > 0) {
            Text(reply.date)
              .fontSize(11)
              .fontColor(Theme.colors().textHint)
              .margin({ left: 8 });
          }
        }
        .width('100%');

        Text(reply.content)
          .fontSize(Dimens.bodySize)
          .fontColor(Theme.colors().textPrimary)
          .lineHeight(20)
          .width('100%')
          .margin({ top: 3 });

        if (reply.thumbUp >= 0) {
          Text('赞 ' + reply.thumbUp)
            .fontSize(11)
            .fontColor(Theme.colors().textHint)
            .margin({ top: 4 });
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)
      .margin({ left: 10 });
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 10, bottom: 10 });
  }

  @Builder
  panelBody() {
    Column() {
      // 标题行：回复数 + 关闭圆钮
      Row() {
        Text('回复' + (this.comment.replyCount > 0 ? ' · ' + this.comment.replyCount : ''))
          .fontSize(Dimens.subtitleSize)
          .fontWeight(FontWeight.Bold)
          .fontColor(Theme.colors().textPrimary)
          .layoutWeight(1);
        Row() {
          Image($r('app.media.ic_close'))
            .width(14)
            .height(14)
            .fillColor(Theme.colors().textSecondary);
        }
        .width(30)
        .height(30)
        .borderRadius(15)
        .justifyContent(FlexAlign.Center)
        .backgroundColor(Theme.colors().chipTint)
        .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
        .onClick(() => {
          this.onClose();
        });
      }
      .width('100%')
      .height(36)
      .alignItems(VerticalAlign.Center);

      // 主评论原文（截断两行，作为上下文）
      Column() {
        Text(this.comment.username.length > 0 ? this.comment.username : '匿名')
          .fontSize(11)
          .fontColor(Theme.colors().textHint)
          .width('100%');
        Text(this.comment.content)
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textSecondary)
          .maxLines(2)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .lineHeight(18)
          .width('100%')
          .margin({ top: 2 });
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 10, right: 10, top: 8, bottom: 8 })
      .borderRadius(10)
      .backgroundColor(Theme.colors().surfaceVariant)
      .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
      .margin({ bottom: 6 });

      if (this.loading && this.replies.length === 0) {
        Row() {
          LoadingProgress()
            .width(16)
            .height(16)
            .color(Theme.colors().primary);
          Text('加载回复…')
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().textHint)
            .margin({ left: 8 });
        }
        .width('100%')
        .padding({ top: 12 })
        .alignItems(VerticalAlign.Center);
      } else if (this.errorMessage.length > 0 && this.replies.length === 0) {
        Column() {
          Text(this.errorMessage)
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().error)
            .width('100%')
            .maxLines(3);
          Text('重试')
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().primary)
            .margin({ top: 8 })
            .onClick(() => {
              this.load();
            });
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .padding({ top: 8 });
      } else if (this.replies.length === 0) {
        Text('还没有回复')
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textHint)
          .width('100%')
          .padding({ top: 10 });
      } else {
        List() {
          ForEach(this.replies, (reply: VideoComment) => {
            ListItem() {
              this.replyRow(reply);
            }
          }, (reply: VideoComment) => this.keyOf(reply));
        }
        .width('100%')
        .layoutWeight(1)
        .scrollBar(BarState.Off)
        .edgeEffect(EdgeEffect.Spring)
        .divider({ strokeWidth: Glass.borderWidth(), color: Theme.colors().divider });
      }
    }
    .width('100%')
    .height('100%')
    .padding(14);
  }

  /** 稳定的 ForEach key：优先站点 id，缺失时用内容指纹 */
  private keyOf(reply: VideoComment): string {
    if (reply.id.length > 0 && reply.id !== '-1') {
      return 'r:' + reply.id;
    }
    if (reply.post.foreignId.length > 0) {
      return 'f:' + reply.post.foreignId;
    }
    return 'k:' + reply.username + '|' + reply.date + '|' + reply.content;
  }

  build() {
    Column() {
      GlassCapsule({ capsuleHeight: this.panelHeight, capsuleRadius: 24, kind: 'panel' }) {
        this.panelBody();
      }
    }
    .width('100%')
    .height(this.panelHeight);
  }
}
