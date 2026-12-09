/**
 * 评论区：首屏 + 分页加载 + 发评论 + 回复 + 点赞 + 举报 + 客户端排序。
 *
 * 设计取舍：
 *  - 默认（embedded=false）评论区整体作为一个可增长 Column 放进详情页的 Scroll
 *    （不再套内层滚动容器，避免 Scroll 嵌套 Scroll）；
 *  - embedded=true（视频详情页「评论」Tab 使用）：只渲染「可独立滚动的评论列表」，
 *    底部悬浮评论输入框（评论数在输入框内左侧，其正上方一行左侧为排序胶囊、右侧为刷新圆钮）
 *    由视频详情页（VideoPage.commentTab）渲染（本组件通过 topInset / bottomInset 给滚动内容
 *    留出悬浮空间），本组件通过 CommentPanelHandle 把父页面的「发送 / 取消回复」转回内部逻辑；
 *  - 分页用「加载更多评论」按钮触发（首屏之外每批 100 条），不依赖外层滚动事件；
 *  - 评论排序（sortType）与视频页排序胶囊共用 AppStorage['commentSortType']：
 *    对齐上游 CommentSortType 客户端排序，只重排已加载的评论 / 子回复，不重新请求站点；
 *    默认站点顺序；
 *  - 评论点赞在 CommentItemView 内发起，成功后回传新对象由本组件整体替换数组；
 *  - 举报：ActionSheet 选理由（上游 report_reason.json 4 项）→ POST 站点举报表单，
 *    成功 Toast「已成功检举该则评论」，失败提示错误（无乐观 UI，不改变列表）；
 *  - 回复（对齐上游 CommentViewModel.postReply / VideoTabScreens）：主列表「回复」用
 *    replyTargetIdOrNull（post.foreignId ?: id）作为 reply-comment-id；成功后用响应里的
 *    comment（新回复）+ parentCommentId（父评论）做本地更新：新回复并入父评论的回复缓存、
 *    父评论 replyCount + 1 / hasMoreReplies = true，不整页刷新、不重新拉取回复列表；
 *    二级回复面板（ReplyPanel）里的回复统一用父评论 id，结果经 VideoPage 转回本组件同一套逻辑；
 *  - 列表版式（PuraPily）：主评论集中在一张 cardBg + 圆角 12 + 1vp 描边的卡片里，
 *    评论之间由本组件绘制 0.5vp 发丝分割线（Theme.divider，PuraPily #E3E5E7 / #101214 近似）；
 *    单条评论本身透明（版式在 CommentItemView：头像 32 / 昵称 12 / 时间 10 / 正文 14 行高 20 /
 *    操作行 28 / 2 条回复预览 + 「共 N 条回复 ›」）；
 *  - 发送结果回调 onPostResult(success)：内嵌模式下父页面（VideoPage 悬浮输入框）据此清空或
 *    保留草稿，不改变原有 onSendingChange(true/false) 的语义；
 *  - CSRF / currentUserId 优先取 HanimeVideo（父组件传入），其次用 loadComment
 *    响应里的值（登录后刷新一次即可拿到最新的）。
 */

import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { Router } from '../../common/Router';
import { Toast } from '../../common/Toast';
import { HanimeApi } from '../../logic/net/HanimeApi';
import { describeError } from '../../logic/net/Errors';
import { AppSettings } from '../../logic/settings/AppSettings';
import {
  PostCommentResult,
  VideoComment,
  VideoComments
} from '../../core/model/Models';
import {
  COMMENT_SORT_SITE,
  sortVideoComments
} from '../../core/parser/CommentParser';
import { buildWatchUrl } from '../../core/util/Urls';
import {
  applyReplyIncrement,
  commentKey
} from '../../viewmodel/video/VideoUiUtils';
import { CommentInputBar } from './CommentInputBar';
import { CommentItemView } from './CommentItemView';
import { InlineEmptyRow, InlineErrorRow, InlineLoadingRow } from './StateViews';

const api: HanimeApi = HanimeApi.getInstance();

/**
 * 举报理由（对齐上游 assets/report_reason.json 与 logic/model/ReportReason.kt）：
 *  - label 是简体中文展示文案（上游按系统语言取 lang.zh-rCN）；
 *  - key 是提交给站点的 reason 值（上游 `ReportReason.reasonKey`，与 zh-rTW 文案一致）。
 * 站点举报接口只认 reasonKey，因此提交时用 key、展示时用 label。
 */
class ReportReasonItem {
  label: string = '';
  key: string = '';

  constructor(label: string, key: string) {
    this.label = label;
    this.key = key;
  }
}

const REPORT_REASONS: ReportReasonItem[] = [
  new ReportReasonItem('煽动仇恨或恶意内容', '煽動仇恨或惡意內容'),
  new ReportReasonItem('暴力或令人反感的内容', '暴力或令人反感的內容'),
  new ReportReasonItem('广告内容或垃圾内容', '廣告內容或垃圾內容'),
  new ReportReasonItem('其他举报理由', '其他檢舉理由')
];

/**
 * 回复目标 id（对齐上游 `VideoComment.replyTargetIdOrNull = post.foreignId ?: id`）。
 *
 * - **主列表**：对某条评论 / 子回复点「回复」时，`reply-comment-id` 用该值；
 * - **二级回复面板**：对任意子回复点「回复」时统一用**父评论 id**（见 ReplyPanel，对齐上游
 *   ChildCommentScreen 的 `viewModel.postReply(currentCommentId, text)`）。
 *
 * 返回空串表示站点既没给点赞表单的 foreign_id、也没给评论 id（未登录时常见），此时不允许回复。
 */
export function replyTargetIdOf(comment: VideoComment): string {
  const foreignId: string = comment.post.foreignId.trim();
  if (foreignId.length > 0) {
    return foreignId;
  }
  const id: string = comment.id.trim();
  if (id.length > 0 && id !== '-1') {
    return id;
  }
  return '';
}

/**
 * 父评论稳定标识（不含点赞数 / 回复数等可变字段）：
 * 用于「按服务端 parentCommentId 定位父评论」以及回复缓存 / 本地新增回复的 key。
 * 不能用 commentKey —— 它把 replyCount 算进了 key，回复成功后就变了。
 */
export function commentIdentityOf(comment: VideoComment): string {
  const target: string = replyTargetIdOf(comment);
  if (target.length > 0) {
    return 'r:' + target;
  }
  return 'k:' + comment.username + '|' + comment.date + '|' + comment.content;
}

/**
 * 宽屏右栏「内嵌模式」下父页面操作评论列表的句柄。
 *
 * 内嵌时标题栏与底部输入条由父页面（视频详情页）固定渲染，但发送/取消回复这两件事需要
 * 复用本组件里的状态（登录校验、回复目标、评论数组替换），而 ArkUI 父组件不能直接调用
 * 子组件方法，因此用「父页面持有句柄、子组件在 aboutToAppear 里注册实现」的方式回调。
 */
export class CommentPanelHandle {
  /** 发表评论 / 回复（内容来自父页面的固定输入条） */
  submit: (text: string) => void = () => {
  };
  /** 取消回复模式（父页面输入条点「取消回复」） */
  cancelReply: () => void = () => {
  };
  /** 回到评论列表顶部（父页面右下角「回顶」圆钮） */
  scrollToTop: () => void = () => {
  };
  /**
   * 二级回复面板发送成功后同步主列表（对齐上游 CommentViewModel.postReply）：
   * 把父评论 replyCount + 1 / hasMoreReplies = true，并把新回复本地插入该父评论的回复列表。
   * 面板自己不改评论列表（列表在本组件里），因此由父页面把结果转进来。
   */
  applyReplyResult: (parentCommentId: string, newReply: VideoComment | null) => void = () => {
  };
}

@Component
export struct CommentSection {
  /** 以下三个属性用 @Prop：父页面登录后/刷新后会用新视频对象重新渲染，普通属性不会同步更新 */
  @Prop videoCode: string = '';
  /** 来自 HanimeVideo 的登录信息（登录后父页面会重新加载并更新） */
  @Prop currentUserId: string = '';
  @Prop csrfToken: string = '';
  /** 站点解析出的评论总数（#tab-comments-count），<=0 时用已加载条数代替 */
  @Prop commentCount: number = 0;
  /** 父页面每次下拉刷新 +1，用来触发评论区一起刷新 */
  @Prop @Watch('onReloadTokenChanged') reloadToken: number = 0;
  onCommentCountChange: (count: number) => void = () => {
  };
  /** 打开某条主评论的「回复」二级面板（由父页面渲染面板） */
  onOpenReplies: (target: VideoComment) => void = () => {
  };
  /**
   * 发送结果回调（主评论 / 回复共用）：success = true 表示站点已接受且本地列表已更新，
   * false 表示未登录 / 缺 token / 接口失败。父页面（VideoPage 悬浮输入框）据此决定
   * 清空还是保留草稿；不改变原有 onSendingChange(true/false) 的语义。
   */
  onPostResult: (success: boolean) => void = () => {
  };
  /**
   * 宽屏右栏内嵌模式（默认 false 保持旧行为）：
   * true 时本组件只渲染「可独立滚动的评论列表」，标题栏 / 输入条由父页面固定提供，
   * 列表本身仍复用同一套加载/分页/回复/点赞逻辑，不再依赖外层 Scroll。
   */
  embedded: boolean = false;
  /**
   * 内嵌模式：列表内容顶部额外留白（评论数 / 刷新已移到底部悬浮输入框，这里只留少量呼吸间距）。
   * 只影响滚动内容的内边距，不改变分页 / 点赞 / 回复 / 发评论逻辑。
   */
  @Prop topInset: number = 0;
  /**
   * 内嵌模式：列表内容底部额外留白（悬浮评论输入框高度 + 间距）。
   * 只影响滚动内容的内边距，不改变分页 / 点赞 / 回复 / 发评论逻辑。
   */
  @Prop bottomInset: number = 0;
  /**
   * 评论排序（对齐上游 ui/screen/video/CommentSortType.kt）：默认站点顺序；
   * 切换后只对已加载评论做客户端重排（不重新请求），子回复同样按此排序。
   *
   * 与 VideoPage 的排序胶囊共用 AppStorage['commentSortType']：用 @StorageProp 而不是
   * @Prop，是为了让 ForEach 里已复用的评论项（CommentItemView）也能响应排序变化
   * （ForEach 不会为保留项重新执行 itemGenerator）。
   */
  @StorageProp('commentSortType') sortType: string = COMMENT_SORT_SITE;
  /** 内嵌模式：父页面通过该句柄触发写评论 / 取消回复 */
  panelHandle: CommentPanelHandle = new CommentPanelHandle();
  /** 内嵌模式：回复目标变化时通知父页面（输入条显示「回复 @xxx」） */
  onReplyNameChange: (name: string) => void = () => {
  };
  /** 内嵌模式：发送状态变化时通知父页面（输入条禁用发送按钮） */
  onSendingChange: (sending: boolean) => void = () => {
  };
  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageProp('loggedIn') loggedIn: boolean = false;
  @State comments: VideoComment[] = [];
  @State loading: boolean = false;
  @State errorMsg: string = '';
  @State hasMore: boolean = false;
  @State nextOffset: number = -1;
  @State loadingMore: boolean = false;
  @State sending: boolean = false;
  @State replyingId: string = '';
  @State replyingKey: string = '';
  @State replyingName: string = '';
  @State responseUid: string = '';
  @State responseToken: string = '';
  private disposed: boolean = false;
  /** 举报请求是否在途（防连点；举报无乐观 UI，成功后只 Toast） */
  private reportBusy: boolean = false;
  /**
   * 父评论回复列表缓存（key = 父评论稳定标识，见 commentIdentityOf）：
   * CommentItemView 在 replyCount 变化时会被 ForEach 按新 key 重建，重建时用这份快照恢复
   * 已加载回复的预览（前 2 条），避免「回复成功 → 重新请求一次回复列表」。
   * 只在 CommentItemView 成功加载回复后回填、回复成功时并入新回复；整页刷新（loadFirst）时清空。
   */
  private replyCache: Map<string, VideoComment[]> = new Map<string, VideoComment[]>();
  /** 内嵌模式的滚动控制器（供父页面「回顶」按钮使用） */
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    if (this.embedded) {
      // 内嵌模式下父页面固定输入条/标题栏，注册句柄让父页面能把用户操作转进来
      this.panelHandle.submit = (text: string) => {
        this.submit(text);
      };
      this.panelHandle.cancelReply = () => {
        this.cancelReply();
      };
      this.panelHandle.scrollToTop = () => {
        this.scrollToTop();
      };
      // 二级回复面板发送成功后由父页面把结果转进来（对齐上游 CommentViewModel.postReply）
      this.panelHandle.applyReplyResult =
        (parentCommentId: string, newReply: VideoComment | null) => {
          this.applyReplyResult(parentCommentId, newReply);
        };
    }
    this.loadFirst();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  onReloadTokenChanged(): void {
    this.loadFirst();
  }

  /** 滚到评论列表顶部（列表可能还没渲染，捕获异常即可） */
  scrollToTop(): void {
    try {
      this.scroller.scrollEdge(Edge.Top);
    } catch (e) {
      // 列表尚未挂载时忽略
    }
  }

  userId(): string {
    if (this.responseUid.length > 0) {
      return this.responseUid;
    }
    return this.currentUserId;
  }

  token(): string {
    if (this.responseToken.length > 0) {
      return this.responseToken;
    }
    return this.csrfToken;
  }

  displayCount(): number {
    if (this.commentCount > 0) {
      return this.commentCount;
    }
    return this.comments.length;
  }

  /**
   * 当前展示顺序：按共享的排序值 sortType 对已加载评论做客户端排序
   * （对齐上游 CommentScreen.sortComments，不重新请求站点）。
   * 默认 COMMENT_SORT_SITE 保持站点返回顺序，返回新数组供 ForEach 整体刷新。
   */
  displayComments(): VideoComment[] {
    return sortVideoComments(this.comments, this.sortType);
  }

  /**
   * ArkTS 规则：@StorageProp 变量不能直接赋给子组件的「常规」属性
   * （编译错误：The '@StorageProp' property 'loggedIn' cannot be assigned to the
   * 'regular' property）。这里转成普通值再传给 CommentItemView。
   */
  loginFlag(): boolean {
    return this.loggedIn;
  }

  async loadFirst(): Promise<void> {
    if (this.videoCode.length === 0) {
      return;
    }
    this.loading = true;
    this.errorMsg = '';
    try {
      const page: VideoComments = await api.getComments(this.videoCode, -1);
      if (this.disposed) {
        return;
      }
      this.comments = page.comments;
      // 整页刷新后旧回复缓存作废：以站点最新列表为准，避免显示过期回复
      this.replyCache.clear();
      this.hasMore = page.hasMoreComments;
      this.nextOffset = page.nextCommentOffset;
      if (page.currentUserId.length > 0) {
        this.responseUid = page.currentUserId;
      }
      if (page.csrfToken.length > 0) {
        this.responseToken = page.csrfToken;
      }
    } catch (e) {
      if (this.disposed) {
        return;
      }
      this.errorMsg = describeError(e as Error);
    }
    this.loading = false;
  }

  async loadMore(): Promise<void> {
    if (this.loadingMore || !this.hasMore) {
      return;
    }
    // HanimeApi.getComments 内部把 offset <= 0 当作首屏（offset=-1 语义），
    // 因此只有 offset > 0 才是有效的「下一批」；否则停止分页，避免重复拉首屏。
    if (this.nextOffset <= 0) {
      this.hasMore = false;
      return;
    }
    this.loadingMore = true;
    try {
      const page: VideoComments = await api.getComments(this.videoCode, this.nextOffset);
      if (this.disposed) {
        return;
      }
      const existing: string[] = [];
      for (let i = 0; i < this.comments.length; i++) {
        existing.push(commentKey(this.comments[i]));
      }
      const merged: VideoComment[] = this.comments.slice();
      for (let i = 0; i < page.comments.length; i++) {
        const item: VideoComment = page.comments[i];
        if (existing.indexOf(commentKey(item)) < 0) {
          merged.push(item);
        }
      }
      this.comments = merged;
      this.hasMore = page.hasMoreComments;
      this.nextOffset = page.nextCommentOffset;
    } catch (e) {
      if (!this.disposed) {
        Toast.show(describeError(e as Error));
      }
    }
    this.loadingMore = false;
  }

  /** 点赞成功后替换列表里的那条评论（整体重赋值才会触发 UI 刷新） */
  replaceComment(updated: VideoComment): void {
    const key: string = commentKey(updated);
    this.comments = this.comments.map((item: VideoComment): VideoComment => {
      return commentKey(item) === key ? updated : item;
    });
  }

  /**
   * 按「稳定标识 / 回复目标 id / 本地 parentKey」在已加载评论里找父评论下标。
   * 服务端 `comment_id` 对应上游的 replyTargetIdOrNull（foreignId ?: id），
   * 这里三种 key 都试一遍，兼容站点偶尔只返回 id 的情况；找不到返回 -1。
   */
  private findCommentIndex(parentKey: string): number {
    if (parentKey.length === 0) {
      return -1;
    }
    for (let i: number = 0; i < this.comments.length; i++) {
      const item: VideoComment = this.comments[i];
      const target: string = replyTargetIdOf(item);
      if (target.length > 0 && target === parentKey) {
        return i;
      }
      if (item.id.length > 0 && item.id === parentKey) {
        return i;
      }
      if (commentIdentityOf(item) === parentKey) {
        return i;
      }
    }
    return -1;
  }

  /** 取该父评论已加载回复的快照（创建 CommentItemView 时传给子组件，重建后无需重新请求） */
  private cachedRepliesOf(comment: VideoComment): VideoComment[] {
    const cached: VideoComment[] | undefined = this.replyCache.get(commentIdentityOf(comment));
    if (cached === undefined) {
      return [];
    }
    return cached;
  }

  /** CommentItemView 成功加载 / 更新回复列表后回传：按父评论稳定标识缓存，供重建时恢复预览 */
  private rememberReplies(comment: VideoComment, replies: VideoComment[]): void {
    if (this.disposed) {
      return;
    }
    this.replyCache.set(commentIdentityOf(comment), replies.slice());
  }

  /** 回复的稳定标识（优先点赞表单 foreign_id，缺失时用作者+时间+内容指纹） */
  private replyStableKey(reply: VideoComment): string {
    const foreignId: string = reply.post.foreignId.trim();
    if (foreignId.length > 0) {
      return 'f:' + foreignId;
    }
    return 'k:' + reply.username + '|' + reply.date + '|' + reply.content;
  }

  /** 列表里按 commentKey + 稳定标识去重后追加一条回复（不修改入参） */
  private withReply(list: VideoComment[], reply: VideoComment): VideoComment[] {
    const key: string = commentKey(reply);
    const identity: string = this.replyStableKey(reply);
    const next: VideoComment[] = list.slice();
    for (let i: number = 0; i < next.length; i++) {
      if (commentKey(next[i]) === key || this.replyStableKey(next[i]) === identity) {
        return next;
      }
    }
    next.push(reply);
    return next;
  }

  /**
   * 回复成功后的本地更新（对齐上游 `CommentViewModel.postReply`）：
   *  - 用服务端 `parentCommentId`（为空时退回本地 parentKey）定位父评论；
   *  - 父评论 replyCount + 1、hasMoreReplies = true（「共 N 条回复 ›」同步 +1）；
   *  - 把响应解析出的新回复并入该父评论的回复缓存，CommentItemView 重建后直接用缓存恢复
   *    2 条预览并显示新回复（不再重新拉取回复列表）；
   *  - 成功返回 true；父评论不在当前已加载列表里（例如列表刚被刷新）返回 false，不做整页刷新。
   */
  applyReplyResult(parentCommentId: string, newReply: VideoComment | null): boolean {
    const parentKey: string = parentCommentId.length > 0 ? parentCommentId : this.replyingKey;
    const index: number = this.findCommentIndex(parentKey);
    if (index < 0) {
      return false;
    }
    const updated: VideoComment = applyReplyIncrement(this.comments[index]);
    if (newReply !== null && newReply.content.length > 0) {
      // 新回复无条件并入回复缓存（原来只在已有缓存时并入）：这样列表卡重建后立刻能在
      // 「共 N 条回复 / 前 2 条预览」里看到自己的回复，不依赖再请求一次 getReplies。
      const identity: string = commentIdentityOf(updated);
      this.replyCache.set(identity, this.withReply(this.cachedRepliesOf(updated), newReply));
    }
    const next: VideoComment[] = this.comments.slice();
    next[index] = updated;
    this.comments = next;
    return true;
  }

  startReply(comment: VideoComment): void {
    if (!this.loggedIn) {
      Toast.show('请先登录');
      Router.openLogin();
      return;
    }
    // 对齐上游 VideoComment.replyTargetIdOrNull = post.foreignId ?: id：
    // 主列表里对评论 / 子回复点「回复」都用它作为 reply-comment-id
    const replyId: string = replyTargetIdOf(comment);
    if (replyId.length === 0) {
      Toast.show('该评论缺少 id，暂时无法回复');
      return;
    }
    this.replyingId = replyId;
    this.replyingKey = commentIdentityOf(comment);
    this.replyingName = comment.username;
    if (this.embedded) {
      this.onReplyNameChange(this.replyingName);
    }
  }

  cancelReply(): void {
    this.replyingId = '';
    this.replyingKey = '';
    this.replyingName = '';
    if (this.embedded) {
      this.onReplyNameChange('');
    }
  }

  /**
   * 举报入口（对齐上游 CommentScreen 的 onReport + CommentReportDialog）：
   * 未登录先引导登录；已登录弹举报理由选择（上游 report_reason.json 的 4 项），
   * 选中后提交站点举报表单（路径 / 字段见 HanimeApi.reportComment，对齐
   * HanimeCommentService.submitReport：csrf、redirect-url、reportable-id/type、reason、userId）。
   */
  reportComment(comment: VideoComment): void {
    if (!this.loggedIn) {
      Toast.show('请先登录');
      Router.openLogin();
      return;
    }
    if (comment.reportableId.length === 0) {
      Toast.show('该评论暂不支持举报');
      return;
    }
    if (this.userId().length === 0 || this.token().length === 0) {
      Toast.show('登录状态已失效，请重新登录');
      Router.openLogin();
      return;
    }
    ActionSheet.show({
      title: '举报评论',
      message: '你觉得他咋了？请选择举报理由',
      autoCancel: true,
      cancel: () => {
      },
      sheets: [
        {
          title: REPORT_REASONS[0].label,
          action: () => {
            this.submitReport(comment, 0);
          }
        },
        {
          title: REPORT_REASONS[1].label,
          action: () => {
            this.submitReport(comment, 1);
          }
        },
        {
          title: REPORT_REASONS[2].label,
          action: () => {
            this.submitReport(comment, 2);
          }
        },
        {
          title: REPORT_REASONS[3].label,
          action: () => {
            this.submitReport(comment, 3);
          }
        }
      ]
    });
  }

  /**
   * 提交举报。成功 Toast「已成功检举该则评论」（对齐上游 Parser.reportCommentResponse 的文案）；
   * 举报没有乐观 UI，失败只提示错误、不改变列表。
   */
  async submitReport(comment: VideoComment, reasonIndex: number): Promise<void> {
    if (this.reportBusy || reasonIndex < 0 || reasonIndex >= REPORT_REASONS.length) {
      return;
    }
    const uid: string = this.userId();
    const token: string = this.token();
    if (uid.length === 0 || token.length === 0) {
      Toast.show('登录状态已失效，请重新登录');
      Router.openLogin();
      return;
    }
    this.reportBusy = true;
    try {
      // redirect-url 与上游一致：当前视频详情页地址（Preferences.baseUrl + watch?v=code）
      const redirectUrl: string = buildWatchUrl(AppSettings.getInstance().getBaseUrl(), this.videoCode);
      // reportable-type 优先用评论块上的 data-reportable-type（comment / reply），
      // 站点改版缺失时按是否子评论兜底。
      const reportableType: string = comment.reportableType.length > 0
        ? comment.reportableType
        : (comment.isChildComment ? 'reply' : 'comment');
      await api.reportComment(
        token,
        uid,
        redirectUrl,
        reportableType,
        comment.reportableId,
        REPORT_REASONS[reasonIndex].key
      );
      if (!this.disposed) {
        Toast.show('已成功检举该则评论');
      }
    } catch (e) {
      if (!this.disposed) {
        Toast.show(describeError(e as Error));
      }
    }
    this.reportBusy = false;
  }

  async submit(text: string): Promise<void> {
    const content: string = text.trim();
    if (content.length === 0 || this.sending) {
      return;
    }
    if (!this.loggedIn) {
      Toast.show('请先登录');
      Router.openLogin();
      return;
    }
    const uid: string = this.userId();
    const token: string = this.token();
    if (uid.length === 0 || token.length === 0) {
      Toast.show('登录状态已失效，请重新登录');
      Router.openLogin();
      return;
    }
    this.sending = true;
    if (this.embedded) {
      this.onSendingChange(true);
    }
    // 发送结果（成功才让父页面清空草稿）：两条分支各自置 true，最后统一回调一次
    let success: boolean = false;
    if (this.replyingId.length > 0) {
      const replyId: string = this.replyingId;
      try {
        const result: PostCommentResult = await api.postReply(replyId, content, token);
        if (!this.disposed) {
          // 对齐上游 CommentViewModel.postReply：不整页刷新、不重新拉取回复列表，
          // 用响应里的 comment（新回复）+ parentCommentId（父评论）做本地更新；
          // parentCommentId 为空时 applyReplyResult 会退回本地 replyTargetIdOrNull 定位父评论。
          this.applyReplyResult(result.parentCommentId, result.comment);
          Toast.show('回复成功');
          this.cancelReply();
          success = true;
        }
      } catch (e) {
        if (!this.disposed) {
          Toast.show(describeError(e as Error));
        }
      }
    } else {
      try {
        const result: PostCommentResult = await api.postComment(content, uid, this.videoCode, token);
        if (!this.disposed) {
          const newComment: VideoComment | null = result.comment;
          if (newComment !== null) {
            const key: string = commentKey(newComment);
            let duplicated: boolean = false;
            for (let i = 0; i < this.comments.length; i++) {
              if (commentKey(this.comments[i]) === key) {
                duplicated = true;
                break;
              }
            }
            if (!duplicated) {
              const next: VideoComment[] = [newComment];
              this.comments = next.concat(this.comments);
            }
          }
          const nextCount: number = result.commentCount > 0 ? result.commentCount : this.displayCount() + 1;
          this.onCommentCountChange(nextCount);
          Toast.show('评论已发布');
          success = true;
        }
      } catch (e) {
        if (!this.disposed) {
          Toast.show(describeError(e as Error));
        }
      }
    }
    this.sending = false;
    if (this.embedded) {
      this.onSendingChange(false);
    }
    if (!this.disposed) {
      this.onPostResult(success);
    }
  }

  @Builder
  header() {
    Row() {
      Row()
        .width(4)
        .height(17)
        .borderRadius(2)
        .linearGradient({
          angle: 180,
          colors: [[Theme.colors().primary, 0.0], [Theme.colors().secondary, 1.0]]
        })
        .margin({ right: 8 });
      Text('评论 (' + this.displayCount() + ')')
        .fontSize(Dimens.subtitleSize)
        .fontWeight(FontWeight.Bold)
        .fontColor(Theme.colors().textPrimary)
        .layoutWeight(1);
      if (this.loading) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(Theme.colors().primary);
      } else {
        Text('刷新')
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textSecondary)
          .padding({ left: 12, right: 12, top: 5, bottom: 5 })
          .borderRadius(999)
          .backgroundColor(Theme.colors().chipTint)
          .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
          .onClick(() => {
            this.loadFirst();
          });
      }
    }
    .width('100%')
    .padding({
      left: Dimens.pagePadding,
      right: Dimens.pagePadding,
      top: 16,
      bottom: 10
    })
    .alignItems(VerticalAlign.Center);
  }

  /**
   * 评论区列表项 key：commentKey + 「后面还有没有评论」后缀。
   *
   * 为什么带后缀：评论间的发丝分割线由本组件按 index 画在 item 内，而 ArkUI 的 ForEach 对相同 key
   * 只移动组件、**不会重新执行 itemGenerator**；切换排序后「末条」易主时 if 条件不会重新求值，
   * 分割线会画错位置（末条没有线 / 中间多一条线）。把「是否末条」编进 key 后，只有末条归属变化的
   * 1~2 个 item 会重建，其余照旧复用（不闪、回复由父组件缓存恢复、不重复请求）。
   */
  private commentItemKey(comment: VideoComment, index: number): string {
    return commentKey(comment) + (index < this.comments.length - 1 ? '|d' : '|l');
  }

  /** 列表本体：加载中 / 错误 / 空态 / 评论 / 分页按钮（窄屏单列与宽屏右栏共用） */
  @Builder
  listContent() {
    if (this.loading && this.comments.length === 0) {
      InlineLoadingRow({ text: '评论加载中…' });
    } else if (this.errorMsg.length > 0 && this.comments.length === 0) {
      InlineErrorRow({
        message: this.errorMsg,
        onRetry: () => {
          this.loadFirst();
        }
      });
    } else if (this.comments.length === 0) {
      InlineEmptyRow({ text: '还没有评论', hint: '来抢第一个沙发～' });
    } else {
      // PuraPily 评论列表：所有主评论集中在一张卡片里（cardBg + 圆角 12 + 1vp 描边），
      // 评论之间由本组件绘制 0.5vp 发丝分割线；单条评论本身透明（版式见 CommentItemView）。
      Column() {
        // 评论列表卡片
        Column() {
          // 客户端排序：displayComments() 每次按 sortType 返回新顺序，item key 含「是否末条」，
          // 切换排序只移动卡片（仅末条归属变化的 1~2 项重建），已加载回复由父组件缓存恢复。
          ForEach(this.displayComments(), (comment: VideoComment, index: number) => {
            Column() {
              CommentItemView({
                comment: comment,
                token: this.token(),
                loggedIn: this.loginFlag(),
                // 回复本地更新 + PuraPily 预览用的参数（父评论 replyCount 变化 → 本项 ForEach key
                // 变化 → 子组件重建，重建时用父组件缓存的回复快照恢复 2 条预览，不再重复请求）：
                //  - cachedReplies：父组件缓存的回复快照（闭包读取，创建时取一次）；
                //  - onRepliesChanged：子组件加载到回复后回填缓存。
                cachedReplies: (): VideoComment[] => this.cachedRepliesOf(comment),
                onRepliesChanged: (replies: VideoComment[]) => {
                  this.rememberReplies(comment, replies);
                },
                onLikeApplied: (updated: VideoComment) => {
                  this.replaceComment(updated);
                },
                onReply: (target: VideoComment) => {
                  this.startReply(target);
                },
                onReport: (target: VideoComment) => {
                  this.reportComment(target);
                },
                onOpenReplies: (target: VideoComment) => {
                  this.onOpenReplies(target);
                }
              });
              // 评论之间：0.5vp 发丝分割线（PuraPily 浅色 #E3E5E7 / 深色 #101214 近似）
              if (index < this.comments.length - 1) {
                Divider()
                  .width('100%')
                  .strokeWidth(0.5)
                  .color(Theme.colors().divider);
              }
            }
            .width('100%');
          }, (comment: VideoComment, index: number): string => this.commentItemKey(comment, index));
        }
        .width('100%')
        .backgroundColor(Theme.colors().cardBg)
        .borderRadius(Dimens.listRadius)
        .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
        .clip(true);

        if (this.loadingMore) {
          InlineLoadingRow({ text: '加载更多评论…' });
        } else if (this.hasMore) {
          Row() {
            Button('加载更多评论')
              .fontSize(13)
              .height(40)
              .borderRadius(20)
              .backgroundColor(Theme.colors().chipTint)
              .fontColor(Theme.colors().textPrimary)
              .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
              .shadow(Glass.cardShadow(Theme.colors().glassShadow))
              .onClick(() => {
                this.loadMore();
              });
          }
          .width('100%')
          .justifyContent(FlexAlign.Center)
          .padding({ top: 14, bottom: 18 });
        } else {
          Text('没有更多评论了')
            .fontSize(Dimens.captionSize)
            .fontColor(Theme.colors().textHint)
            .width('100%')
            .textAlign(TextAlign.Center)
            .padding({ top: 14, bottom: 18 });
        }
      }
      .width('100%')
      .padding({ left: Dimens.pagePadding, right: Dimens.pagePadding });
    }
  }

  /** 旧行为（窄屏单列 / 详情页底部）：标题 + 输入条 + 列表顺序排列，整体放进页面外层 Scroll */
  @Builder
  standardBody() {
    Column() {
      this.header();

      if (this.loggedIn) {
        CommentInputBar({
          placeholder: this.replyingName.length > 0 ? ('回复 @' + this.replyingName + '…') : '说点什么…',
          replyToName: this.replyingName,
          sending: this.sending,
          onSend: (text: string) => {
            this.submit(text);
          },
          onCancelReply: () => {
            this.cancelReply();
          }
        });
      } else {
        Column() {
          Row() {
            Text('登录后参与评论')
              .fontSize(Dimens.captionSize)
              .fontColor(Theme.colors().textSecondary)
              .layoutWeight(1);
            Button('去登录')
              .fontSize(12)
              .height(30)
              .borderRadius(15)
              .backgroundColor(Theme.colors().primary)
              .fontColor(Theme.colors().onPrimary)
              .onClick(() => {
                Router.openLogin();
              });
          }
          .width('100%')
          .padding({ left: 14, right: 6, top: 5, bottom: 5 })
          .borderRadius(999)
          .backgroundColor(Theme.colors().chipTint)
          .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
          .alignItems(VerticalAlign.Center);
        }
        .width('100%')
        .padding({ left: Dimens.pagePadding, right: Dimens.pagePadding, top: 4, bottom: 6 });
      }

      this.listContent();
    }
    .width('100%');
  }

  build() {
    if (this.embedded) {
      // 宽屏右栏：只负责「独立滚动的列表」，悬浮输入框 / 刷新圆钮由视频详情页提供
      Scroll(this.scroller) {
        Column() {
          this.listContent();
        }
        .width('100%')
        // 顶部只留少量呼吸（评论数 / 刷新已移到底部悬浮输入框），
        // 底部留出悬浮评论输入框高度，最后一条评论不被遮挡
        .padding({ top: this.topInset, bottom: 12 + this.bottomInset });
      }
      .width('100%')
      .height('100%')
      .scrollBar(BarState.Off)
      .edgeEffect(EdgeEffect.Spring);
    } else {
      this.standardBody();
    }
  }
}
