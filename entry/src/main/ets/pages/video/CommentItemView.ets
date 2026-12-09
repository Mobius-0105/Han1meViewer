/**
 * 单条主评论（严格对齐 PuraPily `CommentItemComponent.ReferenceComment()` 的布局 / 交互）。
 *
 * 视觉 / 交互借鉴 PuraPily（GPL-3.0，本工程只做独立实现的观感与交互借鉴，见
 * docs/UI_STYLE.md、THIRD_PARTY_NOTICES.md），尺寸统一换成我们的 Theme 颜色与图标：
 *  - 外层 Row({ space: 12 })，padding 左右 12 / 上下 14，顶部对齐；
 *  - 头像 32×32（圆角 16）；右侧 Column({ space: 8 })、layoutWeight(1)、左对齐：
 *      · 昵称 12 / textSecondary、单行省略；
 *      · 时间 10 / textHint；
 *      · 正文 14 / 行高 20，折叠 8 行；超过 180 字显示「展开全文 / 收起」（12 / primary、
 *        宽 100%、最小高 28、左对齐）；点正文 = 回复该评论（PuraPily onTextTap）；
 *      · 操作行高 28、margin-top 2：👍 16 + 数字 11（已赞 secondary 高亮、padding-right 8）、
 *        👎 32×28 居中（已踩高亮）、文字「回复」32×28 居中 11 hint、Blank 后「更多」24×28；
 *      · 回复预览容器（有回复时）：CommentReplySurface 风格（浅色 surfaceVariant / 深色比卡片
 *        更深一档、圆角 4、宽 100%、上下 padding 6），逐条渲染已加载的前 2 条回复为
 *        「昵称：内容」前缀文本（昵称 12 primary、正文 13、最多 3 行、无头像气泡），
 *        行 padding 10/4、minHeight 28；点击任一行 → 父页面「评论详情」面板；
 *        条数多于已展示时底部一行「共 N 条回复 ›」（12 primary、minHeight 28、padding 10/4）。
 *        预览里没有点赞 / 回复 / 举报等操作，全部在详情面板里做。
 *
 * 数据与父组件能力（保持不变）：
 *  - 子回复首屏自动加载一次 getReplies，只用于补齐预览（串行队列，避免几十条评论并发打限流）；
 *    加载中 / 失败不显示任何错误，失败时仍展示「共 N 条回复 ›」；
 *  - 父组件回复成功后把新回复并入缓存（CommentSection.applyReplyResult），本组件重建时用
 *    cachedReplies 恢复预览，不重复请求；
 *  - 点赞 / 点踩：调 api.likeComment，成功后用 onLikeApplied 把新对象交回父组件整体替换；
 *  - 举报 / 复制仍在「更多」菜单里（按登录用户名近似判断是否本人评论）。
 *
 * 为什么不再有「点赞最高回复气泡 / 就地展开」：PuraPily 的卡片只做 2 条预览 + 「共 N 条回复 ›」，
 * 长回复 / 全部回复一律进二级面板（ReplyPanel），卡片高度因此稳定、翻页不必越过超高热评。
 */

import { Theme } from '../../common/Theme';
import { Router } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { BusinessError, pasteboard } from '@kit.BasicServicesKit';
import { HanimeApi } from '../../logic/net/HanimeApi';
import { describeError } from '../../logic/net/Errors';
import {
  VideoComment,
  VideoComments,
  emptyVideoComment
} from '../../core/model/Models';
import {
  COMMENT_SORT_SITE,
  sortVideoComments
} from '../../core/parser/CommentParser';
import {
  applyCommentLike,
  copyVideoComment
} from '../../viewmodel/video/VideoUiUtils';

const api: HanimeApi = HanimeApi.getInstance();

/** 主评论头像直径 / 圆角（PuraPily：32 圆形） */
const AVATAR_SIZE: number = 32;
/** 正文折叠行数（PuraPily：maxLines 8） */
const CONTENT_COLLAPSED_LINES: number = 8;
/** 正文超过该字符数显示「展开全文 / 收起」（PuraPily：180 字） */
const CONTENT_EXPAND_CHARS: number = 180;
/** 回复预览最多展示条数（PuraPily：前 2 条） */
const PREVIEW_REPLY_COUNT: number = 2;
/** 预览回复正文最多行数（PuraPily：3 行内前缀文本） */
const PREVIEW_REPLY_LINES: number = 3;
/** 预览行 / 「共 N 条回复」行的最小高度与内边距（PuraPily：minHeight 28、padding 10/4） */
const PREVIEW_ROW_MIN_HEIGHT: number = 28;
const PREVIEW_ROW_PADDING_H: number = 10;
const PREVIEW_ROW_PADDING_V: number = 4;
/** 操作行高度（PuraPily：28） */
const ACTION_ROW_HEIGHT: number = 28;
/** 回复预览容器圆角（PuraPily CommentReplySurface：4） */
const REPLY_SURFACE_RADIUS: number = 4;

/**
 * 子回复自动加载队列：首屏每条主评论都会自动拉一次回复（只为了出 2 条预览），
 * 串行执行避免一口气并发几十个请求把站点打限流（只影响加载时机，不影响展示策略）。
 */
let replyAutoLoadChain: Promise<void> = Promise.resolve();

function enqueueReplyAutoLoad(task: () => Promise<void>): void {
  replyAutoLoadChain = replyAutoLoadChain.then((): Promise<void> => task()).catch((): void => {
  });
}

@Component
export struct CommentItemView {
  @Prop @Watch('onCommentChanged') comment: VideoComment = emptyVideoComment();
  /** 发表评论/回复所需的 CSRF token（未登录时为空串）——用 @Prop 保证登录后父组件刷新时同步更新 */
  @Prop token: string = '';
  @Prop loggedIn: boolean = false;
  /**
   * 父组件缓存的「已加载回复」快照（CommentSection 按父评论稳定标识保存）。
   * 用闭包而不是 @Prop 数组：ForEach 复用已有项时不会重新执行 itemGenerator，本组件只在创建时
   * 读一次即可（父评论 replyCount 变化会让 ForEach key 变化、本组件重建）。
   */
  cachedReplies: () => VideoComment[] = () => [];
  /** 已加载回复列表变化：回传父组件缓存（本组件重建时恢复预览，避免重复请求回复列表） */
  onRepliesChanged: (replies: VideoComment[]) => void = () => {
  };
  /**
   * 评论排序（与 VideoPage 排序胶囊 / CommentSection 共用 AppStorage['commentSortType']）：
   * 预览里的 2 条回复按同一规则取「最前面」的两条（默认站点顺序）。用 @StorageProp 是为了在
   * ForEach 复用已渲染项（不会重新执行 itemGenerator）时也能响应排序切换。
   */
  @StorageProp('commentSortType') sortType: string = COMMENT_SORT_SITE;
  /** 点赞 / 点踩成功：把更新后的评论对象交回父组件替换 */
  onLikeApplied: (updated: VideoComment) => void = () => {
  };
  onReply: (comment: VideoComment) => void = () => {
  };
  onReport: (comment: VideoComment) => void = () => {
  };
  /** 打开「评论详情」面板（父页面 ReplyPanel 自己按评论 id 拉全部回复） */
  onOpenReplies: (comment: VideoComment) => void = () => {
  };
  @StorageLink('themeMode') themeMode: string = 'system';
  /** 当前登录用户名：用于判断「他人评论」（站点评论块没有作者 id，只能按用户名近似判断） */
  @StorageProp('username') accountUsername: string = '';
  /** 预览用的已加载回复（最多 2 条会渲染，其余只在「共 N 条回复」里计数） */
  @State replyList: VideoComment[] = [];
  /** 主评论点赞 / 点踩请求在途（防连点） */
  @State reactionBusy: boolean = false;
  /** 主评论正文是否展开全文 */
  @State contentExpanded: boolean = false;
  /** 是否已发起过一次子回复加载（自动 / 重试都算；只防重复请求，不参与 UI） */
  private replyLoading: boolean = false;
  private lastReplyCount: number = 0;
  private disposed: boolean = false;

  aboutToAppear(): void {
    this.lastReplyCount = this.comment.replyCount;
    // 父评论被整体替换会重建本组件（ForEach key 含 replyCount）：先用父组件缓存恢复预览，
    // 缓存已够看预览时不再请求站点（对齐「本地插入、不重新拉取」）。
    const cached: VideoComment[] = this.cachedReplies();
    if (cached.length > 0) {
      this.replyList = cached.slice();
    }
    // 默认折叠但先加载一次：折叠态要展示前 2 条回复预览，因此有回复提示就自动拉一次
    if (this.hasRepliesHint() && this.needsPreviewLoad()) {
      this.requestReplies(true);
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  /** 是否有子回复需要展示：replyCount 或「还有更多回复」标记任一存在 */
  hasRepliesHint(): boolean {
    return this.comment.replyCount > 0 || this.comment.hasMoreReplies;
  }

  /** 预览需要的条数：总数不足 2 条时只补到总数，避免多请求 */
  private previewTarget(): number {
    const total: number = this.totalReplyCount();
    return total < PREVIEW_REPLY_COUNT ? total : PREVIEW_REPLY_COUNT;
  }

  /** 已加载回复还不够预览：需要（且只需）自动拉一次 */
  private needsPreviewLoad(): boolean {
    // 站点只给了「还有更多回复」而没给数量（replyCount = 0）时，totalReplyCount 也是 0，
    // 仍要拉一次才知道预览内容；加载成功后 totalReplyCount 取已加载条数。
    if (this.replyList.length === 0 && this.hasRepliesHint()) {
      return true;
    }
    return this.replyList.length < this.previewTarget();
  }

  /**
   * 父组件替换评论时的兜底：replyCount 变化且预览条数不够时补一次加载。
   * 正常情况下 ForEach key 含 replyCount 会重建本组件（走 aboutToAppear），这里只兜原地更新场景。
   */
  onCommentChanged(): void {
    if (this.comment.replyCount === this.lastReplyCount) {
      return;
    }
    this.lastReplyCount = this.comment.replyCount;
    if (!this.needsPreviewLoad() || this.replyLoading) {
      return;
    }
    if (this.hasRepliesHint()) {
      this.requestReplies(false);
    }
  }

  // ---------------------------------------------------------------------------
  // 回复预览数据
  // ---------------------------------------------------------------------------

  /** 回复总数：站点 replyCount 可能大于已加载条数，取较大值（与「共 N 条回复」一致） */
  totalReplyCount(): number {
    return this.comment.replyCount > this.replyList.length ? this.comment.replyCount : this.replyList.length;
  }

  /** 预览展示的前 2 条回复（按当前评论排序取最前面的两条） */
  previewReplies(): VideoComment[] {
    const sorted: VideoComment[] = sortVideoComments(this.replyList, this.sortType);
    return sorted.slice(0, PREVIEW_REPLY_COUNT);
  }

  /** 回复数是否多于已展示条数：是则底部出「共 N 条回复 ›」 */
  private hasHiddenReplies(): boolean {
    return this.totalReplyCount() > this.previewReplies().length;
  }

  /** 是否有回复区（站点回复数或已加载列表任一非空） */
  private showReplyPreview(): boolean {
    return this.totalReplyCount() > 0;
  }

  /** 首屏自动加载走串行队列（避免几十条评论同时请求）；其它场景（重试 / 兜底）立即加载 */
  private requestReplies(auto: boolean): void {
    if (auto) {
      enqueueReplyAutoLoad((): Promise<void> => this.loadReplies());
      return;
    }
    this.loadReplies();
  }

  /**
   * 拉一次子回复，只用于 2 条预览。
   * 失败时**不显示错误**：卡片仍展示「共 N 条回复 ›」，点它进详情面板（面板里有完整错误 / 重试）。
   */
  private async loadReplies(): Promise<void> {
    if (this.disposed || this.replyLoading) {
      return;
    }
    const replyId: string = this.replyId();
    if (replyId.length === 0) {
      return;
    }
    this.replyLoading = true;
    try {
      const page: VideoComments = await api.getReplies(replyId);
      if (this.disposed) {
        return;
      }
      // 站点响应偶尔比本地插入慢（刚发的回复还没出现在 getReplies 里）：把已有的本地回复并回去，
      // 避免自己的回复在预览里闪一下消失；顺序以站点列表为准，本地新增的排到末尾。
      this.replyList = this.mergeReplies(page.comments, this.replyList);
      this.lastReplyCount = this.comment.replyCount;
      this.onRepliesChanged(this.replyList);
    } catch (e) {
      // 预览加载失败不打扰用户：不显示错误，仍由「共 N 条回复 ›」提供入口
    }
    this.replyLoading = false;
  }

  /** 把 local 里站点响应暂时没有的回复合并到 fresh 末尾（按稳定标识去重，不修改入参） */
  private mergeReplies(fresh: VideoComment[], local: VideoComment[]): VideoComment[] {
    const next: VideoComment[] = fresh.slice();
    for (let i: number = 0; i < local.length; i++) {
      const candidate: VideoComment = local[i];
      const identity: string = this.replyIdentity(candidate);
      let found: boolean = false;
      for (let j: number = 0; j < next.length; j++) {
        if (this.replyIdentity(next[j]) === identity) {
          found = true;
          break;
        }
      }
      if (!found) {
        next.push(candidate);
      }
    }
    return next;
  }

  /** 子回复的稳定标识（预览 ForEach key，回复列表替换后同一条回复可复用节点） */
  replyIdentity(reply: VideoComment): string {
    if (reply.post.foreignId.length > 0) {
      return 'f:' + reply.post.foreignId;
    }
    return 'k:' + reply.username + '|' + reply.date + '|' + reply.content;
  }

  /** 站点回复接口需要的评论 id；未登录时 id 可能是 -1，退回 post.foreignId */
  private replyId(): string {
    if (this.comment.id.length > 0 && this.comment.id !== '-1') {
      return this.comment.id;
    }
    return this.comment.post.foreignId;
  }

  // ---------------------------------------------------------------------------
  // 主评论正文 / 举报判断
  // ---------------------------------------------------------------------------

  /** 是否需要「展开全文」：PuraPily 按字符数 180 判断（折叠 8 行） */
  private shouldShowExpandContent(): boolean {
    return this.comment.content.length > CONTENT_EXPAND_CHARS;
  }

  /**
   * 是否本人评论：站点评论块没有解析作者 id（只有用户名），
   * 因此用「登录用户名 == 评论作者名」近似判断；登录名为空时一律视为他人。
   */
  isOwnComment(comment: VideoComment): boolean {
    const self: string = this.accountUsername.trim();
    if (self.length === 0) {
      return false;
    }
    return comment.username.trim() === self;
  }

  /** 是否展示「举报」：站点给了 reportableId 且不是本人评论（对齐上游只举报他人评论） */
  canReport(comment: VideoComment): boolean {
    return comment.reportableId.length > 0 && !this.isOwnComment(comment);
  }

  // ---------------------------------------------------------------------------
  // 点赞 / 点踩
  // ---------------------------------------------------------------------------

  async toggleLike(): Promise<void> {
    if (!this.loggedIn) {
      Toast.show('请先登录');
      Router.openLogin();
      return;
    }
    if (this.reactionBusy) {
      return;
    }
    const post = this.comment.post;
    if (post.foreignId.length === 0) {
      Toast.show('该评论暂不支持点赞');
      return;
    }
    this.reactionBusy = true;
    const wasLiked: boolean = post.likeCommentStatus;
    try {
      // type = 'comment'（主评论）；子评论站点用 'reply'
      await api.likeComment(this.token, 'comment', post.foreignId, true,
        post.commentLikesCount, post.commentLikesSum,
        post.likeCommentStatus, post.unlikeCommentStatus);
      const updated: VideoComment = applyCommentLike(this.comment, !wasLiked);
      this.onLikeApplied(updated);
      Toast.show(wasLiked ? '已取消点赞' : '已点赞');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
    this.reactionBusy = false;
  }

  /**
   * 主评论点踩 / 取消点踩（对齐上游 onThumbDown → likeComment(isPositive=false)）。
   *
   * 站点只有一个「推 - 噓」净分（thumbUp），没有独立的踩计数，因此操作行里 👍 展示数字、
   * 👎 只展示选中态（与 PuraPily 的展示一致，不伪造踩数）。
   * 本地状态按上游 decLikesCount：点踩净分 -1，取消点踩 +1；同时清掉点赞态。
   */
  async toggleDislike(): Promise<void> {
    if (!this.loggedIn) {
      Toast.show('请先登录');
      Router.openLogin();
      return;
    }
    if (this.reactionBusy) {
      return;
    }
    const post = this.comment.post;
    if (post.foreignId.length === 0) {
      Toast.show('该评论暂不支持点踩');
      return;
    }
    this.reactionBusy = true;
    const wasDisliked: boolean = post.unlikeCommentStatus;
    try {
      // 对齐上游 onThumbDown：is_positive=0，只带「之前有没有踩过」unlikeCommentStatus，
      // likeCommentStatus 传 false（与 NetworkRepo.likeComment 的调用参数一致）。
      await api.likeComment(this.token, 'comment', post.foreignId, false,
        post.commentLikesCount, post.commentLikesSum,
        false, post.unlikeCommentStatus);
      const updated: VideoComment = this.applyDislike(this.comment, !wasDisliked);
      this.onLikeApplied(updated);
      Toast.show(wasDisliked ? '已取消点踩' : '已点踩');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
    this.reactionBusy = false;
  }

  /**
   * 点踩成功后的本地状态（对齐上游 VideoComments.VideoComment.decLikesCount）：
   * thumbUp 是站点「推 - 噓」净分，点踩 -1、取消点踩 +1；点踩同时清掉点赞态。
   * 净分不低于 0（站点展示上不会出现负数，避免 0 分评论被点踩后变成 -1 的怪异文案）。
   */
  private applyDislike(comment: VideoComment, disliked: boolean): VideoComment {
    const next: VideoComment = copyVideoComment(comment);
    if (disliked) {
      if (next.thumbUp > 0) {
        next.thumbUp = next.thumbUp - 1;
      }
      next.post.unlikeCommentStatus = true;
      next.post.likeCommentStatus = false;
    } else {
      if (next.thumbUp >= 0) {
        next.thumbUp = next.thumbUp + 1;
      }
      next.post.unlikeCommentStatus = false;
    }
    return next;
  }

  // ---------------------------------------------------------------------------
  // 主评论「更多」菜单：复制文本 / 举报（保留原有举报能力，未登录时由父组件引导登录）
  // ---------------------------------------------------------------------------

  /** 复制评论正文到剪贴板（PuraPily 操作菜单里的「复制」） */
  private copyContent(): void {
    const text: string = this.comment.content;
    if (text.length === 0) {
      Toast.show('没有可复制的内容');
      return;
    }
    try {
      const data: pasteboard.PasteData =
        pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, text);
      pasteboard.getSystemPasteboard().setData(data).then(() => {
        Toast.show('评论已复制');
      }).catch((err: BusinessError) => {
        Toast.show('复制失败：' + err.message);
      });
    } catch (e) {
      Toast.show('复制失败');
    }
  }

  /**
   * 打开主评论操作菜单（PuraPily 的 CommentActionMenu 观感用项目已有的 ActionSheet 承载，
   * 不引入自定义弹窗材质体系）：复制文本 + 举报（仅他人评论）。
   */
  private openMoreMenu(): void {
    if (this.canReport(this.comment)) {
      ActionSheet.show({
        title: '评论操作',
        message: '复制评论内容，或举报这条评论',
        autoCancel: true,
        cancel: () => {
        },
        sheets: [
          {
            title: '复制文本',
            action: () => {
              this.copyContent();
            }
          },
          {
            title: '举报',
            action: () => {
              this.onReport(this.comment);
            }
          }
        ]
      });
      return;
    }
    ActionSheet.show({
      title: '评论操作',
      message: '复制这条评论的内容',
      autoCancel: true,
      cancel: () => {
      },
      sheets: [
        {
          title: '复制文本',
          action: () => {
            this.copyContent();
          }
        }
      ]
    });
  }

  // ---------------------------------------------------------------------------
  // UI
  // ---------------------------------------------------------------------------

  /** 已选中的操作图标 / 文字颜色（PuraPily：#D34E7E；本工程用主题强调色 secondary） */
  private actionColor(selected: boolean): string {
    return selected ? Theme.colors().secondary : Theme.colors().textHint;
  }

  /** 点赞数文本：未登录 / 未解析（-1）时显示「赞」 */
  private likeText(): string {
    return this.comment.thumbUp >= 0 ? this.comment.thumbUp.toString() : '赞';
  }

  /**
   * 回复预览容器底色：
   *  - 浅色：Theme.surfaceVariant（#E8EAEE，PuraPily #F1F2F3 近似）；
   *  - 深色：比评论卡 cardBg（#17181A）更深一档的 Theme.background（#101114，PuraPily #0A0B0C 近似）。
   */
  private replySurfaceColor(): string {
    return Theme.isDark() ? Theme.colors().background : Theme.colors().surfaceVariant;
  }

  /** 操作行：👍 数字（选中 secondary）、👎（选中 secondary）、文字「回复」、右侧「更多」 */
  @Builder
  actionRow() {
    Row() {
      // 点赞：图标 + 数字，高 28、padding-right 8（与 PuraPily 一致，下一格自带 8vp 内缩）
      Row({ space: 4 }) {
        Image($r('app.media.ic_thumb_up'))
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(this.actionColor(this.comment.post.likeCommentStatus));
        Text(this.likeText())
          .fontSize(11)
          .fontColor(this.actionColor(this.comment.post.likeCommentStatus))
          .maxLines(1);
      }
      .height(ACTION_ROW_HEIGHT)
      .padding({ right: 8 })
      .alignItems(VerticalAlign.Center)
      .flexShrink(0)
      .opacity(this.reactionBusy ? 0.6 : 1)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        this.toggleLike();
      });

      // 点踩：32×28 居中，只展示选中态（站点没有独立踩计数）
      Row() {
        Image($r('app.media.ic_thumb_down'))
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(this.actionColor(this.comment.post.unlikeCommentStatus));
      }
      .width(32)
      .height(ACTION_ROW_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .opacity(this.reactionBusy ? 0.6 : 1)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        this.toggleDislike();
      });

      // 回复：本工程没有回复图标，PuraPily 同位置的分享图标这里换成文字「回复」11 号
      Row() {
        Text('回复')
          .fontSize(11)
          .fontColor(Theme.colors().textHint);
      }
      .width(32)
      .height(ACTION_ROW_HEIGHT)
      .justifyContent(FlexAlign.Center)
      .flexShrink(0)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        this.onReply(this.comment);
      });

      Blank();

      // 更多：24×28、右对齐（复制 / 举报菜单保留）
      Row() {
        Image($r('app.media.ic_more'))
          .width(16)
          .height(16)
          .objectFit(ImageFit.Contain)
          .fillColor(Theme.colors().textHint);
      }
      .width(24)
      .height(ACTION_ROW_HEIGHT)
      .justifyContent(FlexAlign.End)
      .flexShrink(0)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
      .onClick(() => {
        this.openMoreMenu();
      });
    }
    .width('100%')
    .height(ACTION_ROW_HEIGHT)
    .margin({ top: 2 })
    .alignItems(VerticalAlign.Center);
  }

  /** 预览里的单条回复：「昵称：内容」前缀文本，最多 3 行，点击进详情面板 */
  @Builder
  previewReplyRow(reply: VideoComment) {
    Row() {
      Text() {
        Span((reply.username.length > 0 ? reply.username : '匿名') + '：')
          .fontSize(12)
          .fontColor(Theme.colors().primary);
        Span(reply.content)
          .fontSize(13)
          .fontColor(Theme.colors().textPrimary);
      }
      .fontSize(13)
      .lineHeight(18)
      .maxLines(PREVIEW_REPLY_LINES)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
      // 回复气泡正文同样可长按选中 / 复制（点击整行进详情面板的行为保留）
      .copyOption(CopyOptions.LocalDevice)
      .width('100%');
    }
    .width('100%')
    .constraintSize({ minHeight: PREVIEW_ROW_MIN_HEIGHT })
    .padding({
      left: PREVIEW_ROW_PADDING_H,
      right: PREVIEW_ROW_PADDING_H,
      top: PREVIEW_ROW_PADDING_V,
      bottom: PREVIEW_ROW_PADDING_V
    })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.onOpenReplies(this.comment);
    });
  }

  /** 「共 N 条回复 ›」行：回复数多于已展示条数时出现，点击进详情面板 */
  @Builder
  replyCountRow() {
    Row() {
      Text('共 ' + this.totalReplyCount() + ' 条回复 ›')
        .fontSize(12)
        .fontColor(Theme.colors().primary)
        .maxLines(1);
    }
    .width('100%')
    .constraintSize({ minHeight: PREVIEW_ROW_MIN_HEIGHT })
    .padding({
      left: PREVIEW_ROW_PADDING_H,
      right: PREVIEW_ROW_PADDING_H,
      top: PREVIEW_ROW_PADDING_V,
      bottom: PREVIEW_ROW_PADDING_V
    })
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      this.onOpenReplies(this.comment);
    });
  }

  /**
   * 回复预览区（PuraPily CommentReplySurface 风格）：
   * 浅色 / 深色不同底色、圆角 4、宽 100%、上下 padding 6；前 2 条回复用前缀文本展示，
   * 条数更多时底部出「共 N 条回复 ›」。没有头像气泡、没有就地展开、没有子回复点赞。
   */
  @Builder
  replyPreview() {
    Column() {
      ForEach(this.previewReplies(), (reply: VideoComment) => {
        this.previewReplyRow(reply);
      }, (reply: VideoComment, index: number): string => this.replyIdentity(reply) + '#' + index);
      if (this.hasHiddenReplies()) {
        this.replyCountRow();
      }
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
    .borderRadius(REPLY_SURFACE_RADIUS)
    .backgroundColor(this.replySurfaceColor())
    .alignItems(HorizontalAlign.Start);
  }

  /** 主评论卡：头像 + 昵称 / 时间 / 正文 / 操作行 / 回复预览（严格按 PuraPily 版式） */
  @Builder
  mainCard() {
    Row({ space: 12 }) {
      Image(this.comment.avatar)
        .width(AVATAR_SIZE)
        .height(AVATAR_SIZE)
        .borderRadius(AVATAR_SIZE / 2)
        .objectFit(ImageFit.Cover)
        .backgroundColor(Theme.colors().surfaceVariant)
        .flexShrink(0);

      Column({ space: 8 }) {
        // 昵称行：12 / textSecondary，单行省略（PuraPily 这里另有 LV / UP 角标，本工程数据没有，跳过）
        Row() {
          Text(this.comment.username.length > 0 ? this.comment.username : '匿名用户')
            .fontSize(12)
            .fontColor(Theme.colors().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1);
        }
        .width('100%')
        .alignItems(VerticalAlign.Center);

        // 时间行：10 / textHint
        if (this.comment.date.length > 0) {
          Text(this.comment.date)
            .fontSize(10)
            .fontColor(Theme.colors().textHint)
            .maxLines(1)
            .width('100%');
        }

        // 正文：14 / 行高 20 / 折叠 8 行；点正文 = 回复该评论（PuraPily onTextTap）；
        // copyOption 让长按可选中词 / 全选复制（长按选中优先，短按仍走回复）
        Text(this.comment.content)
          .fontSize(14)
          .lineHeight(20)
          .fontColor(Theme.colors().textPrimary)
          .width('100%')
          .maxLines(this.contentExpanded ? 1000 : CONTENT_COLLAPSED_LINES)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .copyOption(CopyOptions.LocalDevice)
          .onClick(() => {
            this.onReply(this.comment);
          });

        // 展开全文 / 收起：12 / primary、宽 100%、最小高 28、左对齐；点击只切换展开，不触发正文回复
        if (this.shouldShowExpandContent()) {
          Text(this.contentExpanded ? '收起' : '展开全文')
            .fontSize(12)
            .fontColor(Theme.colors().primary)
            .width('100%')
            .constraintSize({ minHeight: 28 })
            .textAlign(TextAlign.Start)
            .onClick(() => {
              this.contentExpanded = !this.contentExpanded;
            });
        }

        this.actionRow();

        if (this.showReplyPreview()) {
          this.replyPreview();
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 14, bottom: 14 })
    .alignItems(VerticalAlign.Top);
  }

  build() {
    this.mainCard();
  }
}
