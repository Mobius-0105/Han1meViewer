/**
 * 「评论详情」面板：点击评论卡片的「查看更多回复」/ 评论卡本体时，从底部滑入的二级面板。
 *
 * 形态对齐 PuraPily CommentThreadPanel（本工程独立实现，不复制其代码）：
 *  - 贴底、通栏全宽，**只有顶部两个 12 圆角**，没有拖拽指示条；白 / 深色卡片底（Theme.colors().cardBg）；
 *  - 面板只占**评论 Tab 内容区**：宽度 = 区域宽、底部对齐区域底部，高度约区域高 92%，
 *    且不超过「区域高 - 键盘高 - 8」（见 replySheetHeight）；键盘弹起时外层容器整体上抬
 *    （VideoPage.replyPanelOverlay）+ 高度收紧，底部输入条始终在输入法上方、面板不越过区域顶部；
 *  - 顶部标题行：「评论详情」16 号 + 右侧关闭图标（ic_close 18，热区 36×40）→ 0.5 分割线；
 *    关闭钮之外，标题行仍支持下滑关闭（向下拖过阈值滑出评论内容区后回调 onSwipeClose）。
 *  - List 内容（单一滚动容器）：
 *      1. 原评论完整卡（头像 32、昵称 12、日期 10、正文 14 不限行、操作行 28：赞 / 踩 / 回复）；
 *      2. 8 高 spacer；
 *      3. 「相关回复共 N 条」12 号 + 右侧「按热度 / 按时间」切换（图标 + 12 号，高 40）；
 *      4. 回复项（按主评论卡样式：头像 32 / 昵称 / 正文 13 / 底部时间 + 回复按钮 + 点赞 + 举报）；
 *      5. 底部 44 高状态行：加载中 / 加载失败点击重试 / 点击加载更多回复 / 没有更多回复了 / 暂无回复，
 *         点击加载，滚动到底（onReachEnd）自动补拉一次；
 *  - 底部输入：PuraPily FloatingCommentEntry 式**悬浮圆角输入条**（「写回复…」/「回复 @xxx…」
 *    placeholder、左侧无图标、右侧发送按钮在聚焦 / 有内容时出现）；点输入条即聚焦弹键盘，
 *    输入条 1~4 行自适应并随内容长高；未登录时同一位置显示「登录后参与回复」悬浮条。
 *
 * 排序（对齐 PuraPily CommentThreadPanel 的「按热度 / 按时间」）：
 *  - 站点回复接口不支持请求排序，切换只对**已加载回复**做客户端排序
 *    （复用 CommentParser 的 sortVideoComments：按热度 = 点赞降序，按时间 = 时间降序），不重新请求；
 *  - 默认「按时间」，与 PuraPily 面板默认一致。
 *
 * 数据：面板自己按父评论 id 调 `getReplies`（与列表页用的是同一个接口），打开面板时总是最新一份。
 *
 * 面板内回复（对齐上游 ChildCommentScreen + CommentViewModel.postReply）：
 *  - 面板里对任意子回复点「回复」，`reply-comment-id` 一律用**父评论 id**；
 *  - 发送成功后：把响应解析出的新回复本地追加到 replies（去重）、清空输入并退出回复目标、
 *    通过 onReplyPosted 把「父评论 id + 新回复」交回详情页（VideoPage → CommentSection 同一套本地更新）；
 *  - 失败保留输入内容（成功才清空，对齐 PuraPily onSend 返回 true 才 clearAll）。
 *
 * 点赞 / 点踩 / 举报：面板内不再依赖 CommentItemView（该组件的就地回复气泡已移除），
 *  - 原评论：赞 / 踩 → api.likeComment(type 'comment')，乐观更新 + 失败回滚 + Toast；
 *  - 子回复：赞 → api.likeComment(type 'reply')，同上；举报 → ActionSheet 选理由后 POST 站点举报表单。
 */

import { HanimeApi } from '../../logic/net/HanimeApi';
import { describeError } from '../../logic/net/Errors';
import {
  PostCommentResult,
  VideoComment,
  VideoComments,
  emptyVideoComment
} from '../../core/model/Models';
import {
  COMMENT_SORT_LATEST,
  COMMENT_SORT_MOST_LIKES,
  sortVideoComments
} from '../../core/parser/CommentParser';
import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';
import { Toast } from '../../common/Toast';
import { Router } from '../../common/Router';
import { AppSettings } from '../../logic/settings/AppSettings';
import { buildWatchUrl } from '../../core/util/Urls';
import { applyCommentLike, commentKey, copyVideoComment } from '../../viewmodel/video/VideoUiUtils';

/** 举报理由（对齐上游 report_reason.json 的 4 项；label 展示、key 提交站点） */
const REPORT_REASON_LABELS: string[] = [
  '煽动仇恨或恶意内容',
  '暴力或令人反感的内容',
  '广告内容或垃圾内容',
  '其他举报理由'
];
const REPORT_REASON_KEYS: string[] = [
  '煽動仇恨或惡意內容',
  '暴力或令人反感的內容',
  '廣告內容或垃圾內容',
  '其他檢舉理由'
];

/**
 * 回复目标 id（对齐上游 `VideoComment.replyTargetIdOrNull = post.foreignId ?: id`）。
 * 二级回复面板里发回复时统一用**父评论 id**，所以这里只用于定位父评论。
 */
function replyTargetIdOf(comment: VideoComment): string {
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

/** 面板高度占「评论 Tab 内容区」高度的比例（PuraPily 评论详情约 90% 屏高，这里取 92%） */
const SHEET_HEIGHT_RATIO: number = 0.92;
/** 面板顶部与评论 Tab 内容区顶部之间至少保留的间距（vp），保证面板绝不超出评论内容区 */
const SHEET_TOP_GAP: number = 8;
/**
 * 面板最小高度（vp）：评论 Tab 区域很矮（横屏分栏 / 播放器展开）时也尽量保证
 * 标题 + 列表 + 输入条可用；但若「区域高 - 键盘高 - 8」比它还小，则以该上限为准（绝不越过区域顶部）。
 */
const SHEET_MIN_HEIGHT: number = 320;
/** 还没拿到评论 Tab 区域高度时的兜底（首次挂载那一帧；与 VideoPage 的兜底同量级） */
const SHEET_FALLBACK_AREA_HEIGHT: number = 640;
/** 顶部圆角（PuraPily 评论详情面板 12） */
const SHEET_TOP_RADIUS: number = 12;
/** 标题行高度（16 号标题 + 36×40 关闭热区垂直居中） */
const SHEET_TITLE_HEIGHT: number = 44;
/** 关闭钮热区（PuraPily 36×40，图标 18） */
const CLOSE_HIT_WIDTH: number = 36;
const CLOSE_HIT_HEIGHT: number = 40;
/** 面板内容左右内边距 */
const SHEET_PADDING: number = 12;
/** 下滑超过该位移（vp）松手即关闭面板 */
const SHEET_DISMISS_DRAG: number = 80;
/** 未过阈值时的回弹时长 */
const SHEET_DRAG_BACK_MS: number = 160;
/** 过阈值后继续滑出评论内容区的时长（滑完才通知父页面卸载，避免二次动画跳变） */
const SHEET_DRAG_OUT_MS: number = 200;
/** 滑出评论内容区的额外位移余量（vp） */
const SHEET_DRAG_OUT_EXTRA: number = 64;
/** 原评论 / 回复项头像直径（PuraPily 32） */
const COMMENT_AVATAR_SIZE: number = 32;
/** 原评论操作行高度（赞 / 踩 / 回复，PuraPily 28） */
const ACTION_ROW_HEIGHT: number = 28;
/** 「相关回复共 N 条」+ 排序切换行高度（PuraPily 40） */
const SUMMARY_ROW_HEIGHT: number = 40;
/** 回复列表末尾状态行高度（PuraPily footer 44） */
const LIST_FOOTER_HEIGHT: number = 44;
/** 悬浮输入条圆角（PuraPily FloatingCommentEntry 胶囊 22） */
const INPUT_RADIUS: number = 22;
/** 悬浮输入条内 TextArea 行高 / 字号 */
const INPUT_FONT_SIZE: number = 15;
const INPUT_LINE_HEIGHT: number = 21;
/** 悬浮输入条单行最小高（与胶囊 44 高一致） */
const INPUT_TEXT_MIN_HEIGHT: number = 24;
/** 输入条 4 行上限 */
const INPUT_TEXT_MAX_HEIGHT: number = 88;
const INPUT_TEXT_MAX_LINES: number = 4;
/** 悬浮输入条右侧发送按钮（聚焦 / 有内容时出现） */
const SEND_FONT_SIZE: number = 13;
const SEND_MIN_WIDTH: number = 56;
const SEND_HEIGHT: number = 32;
const SEND_RADIUS: number = 16;
/** 回复目标 chip 高度 */
const REPLY_CHIP_HEIGHT: number = 24;

/**
 * 底部面板高度（vp）：**评论 Tab 内容区**高度 × 92%，且不超过「区域高 - 键盘高 - 8」。
 *  - 坐标原点就是评论 Tab 内容区（面板挂在 VideoPage.commentTab() 的 Stack 里，不再整窗浮层），
 *    因此这里只接区域高度，不再依赖整窗高度 / 状态栏高度；
 *  - 键盘收起：高度 = min(区域高 × 0.92, 区域高 - 8)，面板顶部与评论内容区顶部至少留 8vp；
 *  - 键盘弹起：外层容器再整体上抬键盘高度（VideoPage.replyPanelOverlay 的 margin），
 *    这里同步扣掉键盘高度收紧，保证面板不越过评论内容区顶部、输入条始终在键盘上方；
 *  - 区域极小 / 键盘极高时按「区域高 - 键盘高 - 8」封顶（哪怕低于最小高度），不让面板越出区域。
 * VideoPage 用同一个函数算外层容器高度 / 滑出位移，两边几何严格一致（导出复用，避免两份公式漂移）。
 */
export function replySheetHeight(areaHeight: number, keyboardHeight: number): number {
  const areaH: number = areaHeight > 0 ? areaHeight : SHEET_FALLBACK_AREA_HEIGHT;
  const keyboard: number = keyboardHeight > 0 ? keyboardHeight : 0;
  const preferred: number = areaH * SHEET_HEIGHT_RATIO;
  const maxAllowed: number = areaH - keyboard - SHEET_TOP_GAP;
  let height: number = preferred < maxAllowed ? preferred : maxAllowed;
  if (height < SHEET_MIN_HEIGHT) {
    // 极小区域 / 极高键盘：最小高度只能在「区域高 - 键盘高 - 8」之内生效，绝不越过评论内容区顶部；
    // 上限非正（键盘比评论内容区还高）时高度归零（此时区域整个被输入法盖住，键盘收起后自动恢复）。
    const floor: number = maxAllowed > 0 ? maxAllowed : 0;
    height = SHEET_MIN_HEIGHT < floor ? SHEET_MIN_HEIGHT : floor;
  }
  return height;
}

@Component
export struct ReplyPanel {
  /** 被回复的那条主评论（面板标题与原文用它的数据） */
  @Prop @Watch('onRootCommentChanged') comment: VideoComment = emptyVideoComment();
  /** 回复需要的 CSRF token（来自详情页；为空时 HanimeApi 会用缓存 token 兜底） */
  token: string = '';
  /** 视频 id：举报接口的 redirect-url 需要（AppSettings.baseUrl + watch?v=code） */
  @Prop videoCode: string = '';
  onClose: () => void = () => {
  };
  /**
   * 回复发送成功后回传详情页（对齐上游 CommentViewModel.postReply 的本地更新）：
   * parentCommentId 是服务端返回的父评论 id（为空时退回本地父评论 id），
   * newReply 是响应解析出的新回复（解析失败为 null，此时只同步父评论计数）。
   */
  onReplyPosted: (parentCommentId: string, newReply: VideoComment | null) => void = () => {
  };
  /** 面板内对原评论点赞 / 点踩后回传（详情页更新 replyPanelComment，重新打开面板时状态一致） */
  onCommentChanged: (comment: VideoComment) => void = () => {
  };
  /**
   * 评论 Tab 内容区高度（vp，父页面 commentTab() 实测回传）：面板高度按它算 92%。
   * 用 @Prop 而不是普通成员：父页面重绘 / 键盘态 / 播放器折叠 / 旋转导致区域高度变化时要能热更新
   * （普通成员只初始化一次）。面板只占评论内容区，不再依赖整窗高度。
   */
  @Prop areaHeight: number = 0;
  /**
   * 当前键盘高度（vp，父页面 AppStorage['keyboardHeight']）：
   * 面板整体上抬这个高度（父页面外层容器已按它抬升），高度也同步按「区域高 - 键盘高」收紧。
   */
  @Prop keyboardHeight: number = 0;
  /**
   * 标题行下滑关闭：本组件已把面板滑出评论内容区，父页面收到后**直接卸载**（不再播关闭动画）。
   */
  onSwipeClose: () => void = () => {
  };
  /**
   * 底部输入条焦点变化：父页面据此切窗口避让 NONE / 启停 TYPE_KEYBOARD 键盘高度轮询。
   */
  onInputFocusChange: (focused: boolean) => void = () => {
  };

  @StorageLink('themeMode') themeMode: string = 'system';
  @StorageLink('systemDark') systemDark: boolean = false;
  @StorageProp('loggedIn') loggedIn: boolean = false;
  /** 底部导航条高度：键盘收起时给悬浮输入条留出安全区（键盘弹起时输入法已盖住导航条，按小间距算） */
  @StorageProp('navBarHeight') navBarHeight: number = 0;

  /** 原评论本地副本（点赞 / 点踩需要替换对象，不能直接改 @Prop） */
  @State rootComment: VideoComment = emptyVideoComment();
  @State replies: VideoComment[] = [];
  @State loading: boolean = true;
  @State errorMessage: string = '';
  /** 悬浮输入条内容（失败时保留，成功才清空） */
  @State inputText: string = '';
  /** 当前要「回复」的作者名（空串 = 直接回复父评论；reply-comment-id 始终用父评论 id） */
  @State replyTargetName: string = '';
  @State sending: boolean = false;
  /** 排序：false = 按时间（默认），true = 按热度（点赞降序）；只客户端重排已加载回复 */
  @State sortByHeat: boolean = false;
  /** 标题行拖拽的实时下移量（vp）：>0 时面板整体下移，松手后回弹或滑出关闭 */
  @State dragDy: number = 0;
  /** 悬浮输入条是否持有焦点（控制右侧发送按钮显隐） */
  @State inputFocused: boolean = false;
  /** 悬浮输入条实际高度（列表底部 contentEndOffset 用，随 1~4 行增长） */
  @State inputEntryHeight: number = 56;
  /** 原评论点赞 / 点踩请求是否在途（防连点） */
  @State reactionBusy: boolean = false;
  /** 子回复点赞请求是否在途（防连点） */
  @State replyLikeBusy: boolean = false;

  private api: HanimeApi = HanimeApi.getInstance();
  private disposed: boolean = false;
  /** 回复列表滚动控制器：本地追加新回复后滚到最前 / 最后，让刚发的回复直接可见 */
  private listScroller: Scroller = new Scroller();
  /** 本次拖拽开始时的位移基准（上一次回弹动画未清零时从当前位置继续累加，避免跳变） */
  private dragBaseDy: number = 0;
  /** 滚动到底自动补拉是否已经试过（站点回复接口一次返回全部，只兜底试一次，避免无限请求） */
  private autoLoadTried: boolean = false;
  /** 举报请求是否在途（防连点；无乐观 UI） */
  private reportBusy: boolean = false;

  aboutToAppear(): void {
    this.rootComment = copyVideoComment(this.comment);
    this.load();
  }

  aboutToDisappear(): void {
    this.disposed = true;
  }

  /** 父页面更新了被回复的主评论（回复成功后 replyCount + 1 / 面板内点赞回传）：同步本地副本 */
  onRootCommentChanged(): void {
    this.rootComment = copyVideoComment(this.comment);
  }

  /** 底部面板高度：与父页面共用同一个公式（见 replySheetHeight 注释），只按评论 Tab 内容区高度算 */
  private sheetHeight(): number {
    return replySheetHeight(this.areaHeight, this.keyboardHeight);
  }

  /** 父评论 id（对齐上游 ChildCommentScreen：面板内回复一律用 currentCommentId） */
  private parentReplyId(): string {
    return replyTargetIdOf(this.rootComment);
  }

  /** 相关回复总数：父评论 replyCount 与已加载条数取大（站点计数可能延迟） */
  private totalReplies(): number {
    return this.rootComment.replyCount > this.replies.length
      ? this.rootComment.replyCount
      : this.replies.length;
  }

  /** 输入条占位文案：选中子回复时显示「回复 @子回复作者…」，否则「写回复…」 */
  private placeholderText(): string {
    if (this.replyTargetName.length > 0) {
      return '回复 @' + this.replyTargetName + '…';
    }
    return '写回复…';
  }

  /** 已加载回复按当前排序展示（客户端排序，不重新请求站点；返回新数组，ForEach 按稳定 key 移动节点） */
  private displayReplies(): VideoComment[] {
    return sortVideoComments(this.replies, this.sortByHeat ? COMMENT_SORT_MOST_LIKES : COMMENT_SORT_LATEST);
  }

  /**
   * 是否还有未加载的回复：站点回复接口一次返回该评论下的全部回复，
   * 正常情况下 replyCount 与已加载条数一致；只有父评论计数比实际拿到的多（站点截断 / 延迟）时才算还有。
   */
  private hasMoreReplies(): boolean {
    return this.rootComment.replyCount > this.replies.length;
  }

  /** 发送按钮可用态：空内容 / 发送中禁用 */
  private canSend(): boolean {
    return !this.sending && this.inputText.trim().length > 0;
  }

  /** 悬浮输入条右侧发送按钮是否显示：聚焦或已有内容时出现（PuraPily FloatingCommentEntry 语义） */
  private showSendButton(): boolean {
    return this.inputFocused || this.inputText.trim().length > 0 || this.sending;
  }

  /** 列表末尾状态行文案（PuraPily footer） */
  private footerText(): string {
    if (this.loading) {
      return '加载中…';
    }
    if (this.errorMessage.length > 0) {
      return '加载失败，点击重试';
    }
    if (this.replies.length === 0) {
      return '暂无回复';
    }
    if (this.hasMoreReplies()) {
      return '点击加载更多回复';
    }
    return '没有更多回复了';
  }

  /** 状态行是否可点击（加载失败重试 / 还有更多回复） */
  private footerActionable(): boolean {
    return !this.loading && (this.errorMessage.length > 0 || this.hasMoreReplies());
  }

  async load(): Promise<void> {
    if (this.disposed) {
      return;
    }
    const id: string = this.parentReplyId();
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
        this.autoLoadTried = false;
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

  /** 列表状态行 / 失败重试：手动重新拉一次回复（站点回复接口无分页，一次拿全量） */
  private retryLoad(): void {
    if (this.loading) {
      return;
    }
    this.load();
  }

  /** 滚动到底自动补拉一次（PuraPily onReachEnd；只在确实还有未加载回复时触发） */
  private onListReachEnd(): void {
    if (this.disposed || this.loading || this.errorMessage.length > 0 || this.autoLoadTried) {
      return;
    }
    if (!this.hasMoreReplies()) {
      return;
    }
    this.autoLoadTried = true;
    this.load();
  }

  /** 切换排序：只重排已加载回复，并把列表回到顶部（用户能看到新顺序的第一条） */
  private switchSort(): void {
    this.sortByHeat = !this.sortByHeat;
    this.autoLoadTried = false;
    setTimeout(() => {
      if (this.disposed) {
        return;
      }
      try {
        this.listScroller.scrollEdge(Edge.Top);
      } catch (e) {
        // 列表尚未挂载时忽略
      }
    }, 40);
  }

  /** 未登录：Toast「请先登录」+ 打开登录页（与评论区其它回复入口同一行为） */
  private requireLogin(): boolean {
    if (this.loggedIn) {
      return false;
    }
    Toast.show('请先登录');
    Router.openLogin();
    return true;
  }

  /** 把焦点交给悬浮输入条（点某条子回复的「回复」后直接输入） */
  private focusInput(): void {
    try {
      this.getUIContext().getFocusController().requestFocus('replyPanelInput');
    } catch (e) {
      // 预览器 / 低版本没有焦点控制器：输入条仍然可点，忽略
    }
  }

  /** 面板里点某条子回复的「回复」：只记录提示用的作者名，reply-comment-id 仍用父评论 id */
  startReplyTo(reply: VideoComment): void {
    if (this.requireLogin()) {
      return;
    }
    this.replyTargetName = reply.username;
    this.focusInput();
  }

  /** 取消回复目标：只清目标，草稿保留（PuraPily 回复目标 chip 的语义） */
  cancelReplyTarget(): void {
    this.replyTargetName = '';
  }

  // ---------------------------------------------------------------------------
  // 原评论 / 子回复的点赞、点踩、举报
  // ---------------------------------------------------------------------------

  /** 登录名（近似判断「是否本人评论」，站点评论块没有解析作者 id） */
  private accountUsername(): string {
    return AppStorage.get<string>('username') ?? '';
  }

  /** 是否本人评论：登录名为空时一律视为他人 */
  private isOwnComment(comment: VideoComment): boolean {
    const self: string = this.accountUsername().trim();
    if (self.length === 0) {
      return false;
    }
    return comment.username.trim() === self;
  }

  /** 是否展示「举报」：站点给了 reportableId 且不是本人评论（对齐上游只举报他人评论） */
  private canReport(comment: VideoComment): boolean {
    return comment.reportableId.length > 0 && !this.isOwnComment(comment);
  }

  /** 原评论点赞 / 取消点赞（乐观更新，失败回滚） */
  async toggleRootLike(): Promise<void> {
    if (this.requireLogin() || this.reactionBusy) {
      return;
    }
    const post = this.rootComment.post;
    if (post.foreignId.length === 0) {
      Toast.show('该评论暂不支持点赞');
      return;
    }
    this.reactionBusy = true;
    const wasLiked: boolean = post.likeCommentStatus;
    try {
      await this.api.likeComment(this.token, 'comment', post.foreignId, true,
        post.commentLikesCount, post.commentLikesSum,
        post.likeCommentStatus, post.unlikeCommentStatus);
      const updated: VideoComment = applyCommentLike(this.rootComment, !wasLiked);
      this.rootComment = updated;
      this.onCommentChanged(updated);
      Toast.show(wasLiked ? '已取消点赞' : '已点赞');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
    this.reactionBusy = false;
  }

  /**
   * 原评论点踩 / 取消点踩（对齐上游 onThumbDown → likeComment(isPositive=false)）：
   * 站点只有一个「推 - 噓」净分（thumbUp），因此操作行 👍 展示数字、👎 只展示选中态，
   * 本地状态按上游 decLikesCount：点踩净分 -1，取消点踩 +1，同时清掉点赞态。
   */
  async toggleRootDislike(): Promise<void> {
    if (this.requireLogin() || this.reactionBusy) {
      return;
    }
    const post = this.rootComment.post;
    if (post.foreignId.length === 0) {
      Toast.show('该评论暂不支持点踩');
      return;
    }
    this.reactionBusy = true;
    const wasDisliked: boolean = post.unlikeCommentStatus;
    try {
      await this.api.likeComment(this.token, 'comment', post.foreignId, false,
        post.commentLikesCount, post.commentLikesSum,
        false, post.unlikeCommentStatus);
      const updated: VideoComment = this.applyDislike(this.rootComment, !wasDisliked);
      this.rootComment = updated;
      this.onCommentChanged(updated);
      Toast.show(wasDisliked ? '已取消点踩' : '已点踩');
    } catch (e) {
      Toast.show(describeError(e as Error));
    }
    this.reactionBusy = false;
  }

  /** 点踩成功后的本地状态（对齐上游 decLikesCount：净分 -1 / +1，同时清掉点赞态） */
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

  /**
   * 子回复点赞 / 取消点赞（对齐上游 CommentViewModel.likeChildComment）：
   * foreign_type = 'reply'，目标 id 优先用点赞表单 foreign_id、缺省退回 reportableId；
   * 先乐观更新本地列表，失败回滚并 Toast。
   */
  async toggleReplyLike(reply: VideoComment): Promise<void> {
    if (this.requireLogin() || this.replyLikeBusy) {
      return;
    }
    const post = reply.post;
    let targetId: string = post.foreignId;
    if (targetId.length === 0) {
      targetId = reply.reportableId;
    }
    if (targetId.length === 0) {
      Toast.show('该回复暂不支持点赞');
      return;
    }
    const identity: string = this.replyStableKey(reply);
    const wasLiked: boolean = post.likeCommentStatus;
    this.replyLikeBusy = true;
    this.replies = this.replies.map((item: VideoComment): VideoComment => {
      return this.replyStableKey(item) === identity ? applyCommentLike(item, !wasLiked) : item;
    });
    try {
      await this.api.likeComment(this.token, 'reply', targetId, true,
        post.commentLikesCount, post.commentLikesSum,
        post.likeCommentStatus, post.unlikeCommentStatus);
      if (!this.disposed) {
        Toast.show(wasLiked ? '已取消点赞' : '已点赞');
      }
    } catch (e) {
      if (!this.disposed) {
        // 失败回滚（applyCommentLike 的正反向对称：+1 后用 liked=true 还原会再加 1，因此反向用 wasLiked）
        this.replies = this.replies.map((item: VideoComment): VideoComment => {
          return this.replyStableKey(item) === identity ? applyCommentLike(item, wasLiked) : item;
        });
        Toast.show(describeError(e as Error));
      }
    }
    this.replyLikeBusy = false;
  }

  /** 举报入口：未登录先引导登录；已登录弹举报理由选择（上游 report_reason.json 的 4 项） */
  reportComment(comment: VideoComment): void {
    if (this.requireLogin()) {
      return;
    }
    if (comment.reportableId.length === 0) {
      Toast.show('该评论暂不支持举报');
      return;
    }
    if (this.token.length === 0) {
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
          title: REPORT_REASON_LABELS[0],
          action: () => {
            this.submitReport(comment, 0);
          }
        },
        {
          title: REPORT_REASON_LABELS[1],
          action: () => {
            this.submitReport(comment, 1);
          }
        },
        {
          title: REPORT_REASON_LABELS[2],
          action: () => {
            this.submitReport(comment, 2);
          }
        },
        {
          title: REPORT_REASON_LABELS[3],
          action: () => {
            this.submitReport(comment, 3);
          }
        }
      ]
    });
  }

  /** 提交举报（字段 / 语义对齐 CommentSection.submitReport 与 HanimeApi.reportComment） */
  async submitReport(comment: VideoComment, reasonIndex: number): Promise<void> {
    if (this.reportBusy || reasonIndex < 0 || reasonIndex >= REPORT_REASON_KEYS.length) {
      return;
    }
    const uid: string = AppStorage.get<string>('userId') ?? '';
    if (uid.length === 0 || this.token.length === 0) {
      Toast.show('登录状态已失效，请重新登录');
      Router.openLogin();
      return;
    }
    this.reportBusy = true;
    try {
      const redirectUrl: string = buildWatchUrl(AppSettings.getInstance().getBaseUrl(), this.videoCode);
      const reportableType: string = comment.reportableType.length > 0
        ? comment.reportableType
        : (comment.isChildComment ? 'reply' : 'comment');
      await this.api.reportComment(
        this.token,
        uid,
        redirectUrl,
        reportableType,
        comment.reportableId,
        REPORT_REASON_KEYS[reasonIndex]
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

  // ---------------------------------------------------------------------------
  // 标题行下滑关闭（PuraPily 面板没有拖拽条，手势挂在标题行上；不做也能用关闭钮 / 点遮罩关）
  // ---------------------------------------------------------------------------

  private dragStart(): void {
    if (this.disposed) {
      return;
    }
    this.dragBaseDy = this.dragDy;
  }

  private dragUpdate(offsetY: number): void {
    if (this.disposed) {
      return;
    }
    const next: number = this.dragBaseDy + offsetY;
    this.dragDy = next > 0 ? next : 0;
  }

  private dragBack(): void {
    animateTo({ duration: SHEET_DRAG_BACK_MS, curve: Curve.Friction }, () => {
      this.dragDy = 0;
    });
  }

  private dragEnd(): void {
    if (this.disposed) {
      return;
    }
    if (this.dragDy >= SHEET_DISMISS_DRAG) {
      // 已过阈值：面板自己继续滑出评论内容区，滑完通知父页面直接卸载（父页面不再播第二段关闭动画）
      // 位移要把外层容器的 keyboardHeight margin 一起补掉，否则键盘开着时面板只滑到一半
      animateTo({ duration: SHEET_DRAG_OUT_MS, curve: Curve.Friction }, () => {
        this.dragDy = this.sheetHeight() + this.keyboardHeight + SHEET_DRAG_OUT_EXTRA;
      });
      setTimeout(() => {
        if (this.disposed) {
          return;
        }
        this.onSwipeClose();
      }, SHEET_DRAG_OUT_MS);
      return;
    }
    this.dragBack();
  }

  private dragCancel(): void {
    this.dragBack();
  }

  // ---------------------------------------------------------------------------
  // 回复发送
  // ---------------------------------------------------------------------------

  /** 回复的稳定标识（优先点赞表单 foreign_id，缺失时用作者+时间+内容指纹） */
  private replyStableKey(reply: VideoComment): string {
    const foreignId: string = reply.post.foreignId.trim();
    if (foreignId.length > 0) {
      return 'f:' + foreignId;
    }
    return 'k:' + reply.username + '|' + reply.date + '|' + reply.content;
  }

  /** 新回复追加到面板列表（按 commentKey + 稳定标识去重）；返回是否真的追加了 */
  private appendReply(reply: VideoComment): boolean {
    const key: string = commentKey(reply);
    const identity: string = this.replyStableKey(reply);
    for (let i: number = 0; i < this.replies.length; i++) {
      if (commentKey(this.replies[i]) === key || this.replyStableKey(this.replies[i]) === identity) {
        return false;
      }
    }
    const next: VideoComment[] = this.replies.slice();
    next.push(reply);
    this.replies = next;
    return true;
  }

  /** 本地追加后滚动让刚发的回复可见（按时间 = 列表底部是较旧回复？新回复时间最新 → 顶部） */
  private scrollToLatest(): void {
    setTimeout(() => {
      if (this.disposed) {
        return;
      }
      try {
        this.listScroller.scrollEdge(this.sortByHeat ? Edge.Bottom : Edge.Top);
      } catch (e) {
        // 列表尚未挂载（空态 / 首次加载）时忽略
      }
    }, 60);
  }

  /**
   * 面板内发送回复：reply-comment-id 用父评论 id；成功后本地追加新回复并把结果交回详情页，
   * 失败保留输入内容并提示错误。
   */
  async submit(): Promise<void> {
    const content: string = this.inputText.trim();
    if (content.length === 0 || this.sending) {
      return;
    }
    if (this.requireLogin()) {
      return;
    }
    const parentId: string = this.parentReplyId();
    if (parentId.length === 0) {
      Toast.show('该评论缺少 id，暂时无法回复');
      return;
    }
    this.sending = true;
    try {
      const result: PostCommentResult = await this.api.postReply(parentId, content, this.token);
      if (this.disposed) {
        return;
      }
      const newReply: VideoComment | null = result.comment;
      const targetParentId: string = result.parentCommentId.length > 0
        ? result.parentCommentId
        : parentId;
      if (newReply !== null) {
        this.appendReply(newReply);
        this.scrollToLatest();
      }
      // 父评论计数 + 主列表同步（对齐上游：即使响应解析失败，只要拿到 parentCommentId 也 +1）
      this.onReplyPosted(targetParentId, newReply);
      // 成功才清空输入并退出回复目标模式；失败（catch）保留内容
      this.inputText = '';
      this.replyTargetName = '';
      Toast.show('回复成功');
      if (newReply === null) {
        // 响应解析异常时没有可插入的本地数据：退回重新加载一次（正常路径不会走到）
        this.load();
      }
    } catch (e) {
      if (!this.disposed) {
        Toast.show(describeError(e as Error));
      }
    }
    this.sending = false;
  }

  // ---------------------------------------------------------------------------
  // UI：评论详情面板结构（标题行 / 原评论卡 / 回复列表 / 悬浮输入条）
  // ---------------------------------------------------------------------------

  /** 顶部标题行：「评论详情」16 号 + 右侧关闭图标（36×40 热区）；整行支持下滑关闭 */
  @Builder
  sheetHeader() {
    Row() {
      Text('评论详情')
        .fontSize(16)
        .fontColor(Theme.colors().textPrimary)
        .maxLines(1)
        .layoutWeight(1);
      Row() {
        Image($r('app.media.ic_close'))
          .width(18)
          .height(18)
          .fillColor(Theme.colors().textSecondary);
      }
      .width(CLOSE_HIT_WIDTH)
      .height(CLOSE_HIT_HEIGHT)
      .justifyContent(FlexAlign.End)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.9 })
      .onClick(() => {
        this.onClose();
      });
    }
    .width('100%')
    .height(SHEET_TITLE_HEIGHT)
    .padding({ left: SHEET_PADDING, right: 8 })
    .alignItems(VerticalAlign.Center)
    .gesture(
      PanGesture({ direction: PanDirection.Vertical })
        .onActionStart(() => {
          this.dragStart();
        })
        .onActionUpdate((event: GestureEvent) => {
          this.dragUpdate(event.offsetY);
        })
        .onActionEnd(() => {
          this.dragEnd();
        })
        .onActionCancel(() => {
          this.dragCancel();
        })
    );
  }

  /** 点赞数文案：>0 显示数字，0 / 未解析显示「赞」（与列表卡同一套展示口径） */
  private likeLabel(count: number): string {
    return count > 0 ? '' + count : '赞';
  }

  /**
   * 原评论完整卡：头像 32 + 昵称 12 / 日期 10 + 正文 14（不限行）+ 操作行 28（赞 / 踩 / 回复）。
   * 无回复预览（回复统一在下方「相关回复」列表里展示，与 PuraPily 评论详情一致）。
   */
  @Builder
  rootCommentCard() {
    Row({ space: 10 }) {
      Image(this.rootComment.avatar)
        .width(COMMENT_AVATAR_SIZE)
        .height(COMMENT_AVATAR_SIZE)
        .borderRadius(COMMENT_AVATAR_SIZE / 2)
        .objectFit(ImageFit.Cover)
        .backgroundColor(Theme.colors().surfaceVariant)
        .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder });
      Column({ space: 6 }) {
        Row({ space: 8 }) {
          Text(this.rootComment.username.length > 0 ? this.rootComment.username : '匿名')
            .fontSize(Dimens.captionSize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .flexShrink(1);
          if (this.rootComment.date.length > 0) {
            Text(this.rootComment.date)
              .fontSize(10)
              .fontColor(Theme.colors().textHint)
              .maxLines(1);
          }
        }
        .width('100%');

        Text(this.rootComment.content)
          .fontSize(Dimens.bodySize)
          .lineHeight(21)
          .fontColor(Theme.colors().textPrimary)
          // 原评论正文支持长按选中 / 复制
          .copyOption(CopyOptions.LocalDevice)
          .width('100%');

        Row() {
          // 赞：图标 + 计数（选中态主色）
          Row({ space: 4 }) {
            Image($r('app.media.ic_thumb_up'))
              .width(16)
              .height(16)
              .fillColor(this.rootComment.post.likeCommentStatus
                ? Theme.colors().primary
                : Theme.colors().textHint);
            Text(this.likeLabel(this.rootComment.thumbUp))
              .fontSize(11)
              .fontColor(this.rootComment.post.likeCommentStatus
                ? Theme.colors().primary
                : Theme.colors().textHint)
              .maxLines(1);
          }
          .height(ACTION_ROW_HEIGHT)
          .padding({ right: 16 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.toggleRootLike();
          });

          // 踩：站点只有「推 - 噓」净分，这里只展示选中态
          Row() {
            Image($r('app.media.ic_thumb_down'))
              .width(16)
              .height(16)
              .fillColor(this.rootComment.post.unlikeCommentStatus
                ? Theme.colors().primary
                : Theme.colors().textHint);
          }
          .height(ACTION_ROW_HEIGHT)
          .padding({ right: 16 })
          .alignItems(VerticalAlign.Center)
          .onClick(() => {
            this.toggleRootDislike();
          });

          // 回复：直接回复原评论作者（reply-comment-id 仍用父评论 id）
          Text('回复')
            .fontSize(11)
            .fontColor(Theme.colors().textSecondary)
            .height(ACTION_ROW_HEIGHT)
            .onClick(() => {
              this.startReplyTo(this.rootComment);
            });
          Blank();
        }
        .width('100%')
        .height(ACTION_ROW_HEIGHT)
        .alignItems(VerticalAlign.Center);
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start);
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ left: SHEET_PADDING, right: SHEET_PADDING, top: 14, bottom: 10 });
  }

  /** 「相关回复共 N 条」+ 右侧「按热度 / 按时间」切换行（高 40，图标 + 12 号字） */
  @Builder
  repliesSummaryRow() {
    Row() {
      Text('相关回复共' + this.totalReplies() + '条')
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textSecondary)
        .maxLines(1);
      Blank();
      Row({ space: 4 }) {
        Image($r('app.media.ic_filter'))
          .width(16)
          .height(16)
          .fillColor(Theme.colors().textSecondary);
        Text(this.sortByHeat ? '按热度' : '按时间')
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textSecondary)
          .maxLines(1);
      }
      .height(SUMMARY_ROW_HEIGHT)
      .padding({ left: 8 })
      .alignItems(VerticalAlign.Center)
      .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.96 })
      .onClick(() => {
        this.switchSort();
      });
    }
    .width('100%')
    .height(SUMMARY_ROW_HEIGHT)
    .padding({ left: SHEET_PADDING, right: SHEET_PADDING })
    .alignItems(VerticalAlign.Center);
  }

  /**
   * 单条回复（按主评论卡样式）：头像 32 + 昵称 12 + 正文 13 +
   * 底部一行：时间（10）/ 回复 / 点赞 / 举报（他人回复且站点给了 reportableId 时）。
   */
  @Builder
  replyItem(reply: VideoComment) {
    Column() {
      Row({ space: 10 }) {
        Image(reply.avatar)
          .width(COMMENT_AVATAR_SIZE)
          .height(COMMENT_AVATAR_SIZE)
          .borderRadius(COMMENT_AVATAR_SIZE / 2)
          .objectFit(ImageFit.Cover)
          .backgroundColor(Theme.colors().surfaceVariant)
          .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder });
        Column({ space: 5 }) {
          Text(reply.username.length > 0 ? reply.username : '匿名')
            .fontSize(Dimens.captionSize)
            .fontWeight(FontWeight.Medium)
            .fontColor(Theme.colors().textSecondary)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .width('100%');
          Text(reply.content)
            .fontSize(Dimens.captionSize + 1)
            .lineHeight(20)
            .fontColor(Theme.colors().textPrimary)
            // 回复正文支持长按选中 / 复制（回复 / 举报 / 点赞按钮的点击行为不变）
            .copyOption(CopyOptions.LocalDevice)
            .width('100%');
          Row() {
            if (reply.date.length > 0) {
              Text(reply.date)
                .fontSize(10)
                .fontColor(Theme.colors().textHint)
                .maxLines(1);
            }
            Blank();
            Text('回复')
              .fontSize(10)
              .fontColor(Theme.colors().textSecondary)
              .height(ACTION_ROW_HEIGHT)
              .padding({ left: 8, right: 8 })
              .onClick(() => {
                this.startReplyTo(reply);
              });
            if (this.canReport(reply)) {
              Text('举报')
                .fontSize(10)
                .fontColor(Theme.colors().textHint)
                .height(ACTION_ROW_HEIGHT)
                .padding({ left: 8, right: 8 })
                .onClick(() => {
                  this.reportComment(reply);
                });
            }
            Row({ space: 3 }) {
              Image($r('app.media.ic_thumb_up'))
                .width(13)
                .height(13)
                .fillColor(reply.post.likeCommentStatus
                  ? Theme.colors().primary
                  : Theme.colors().textHint);
              if (reply.thumbUp >= 0) {
                Text(this.likeLabel(reply.thumbUp))
                  .fontSize(10)
                  .fontColor(reply.post.likeCommentStatus
                    ? Theme.colors().primary
                    : Theme.colors().textHint)
                  .maxLines(1);
              }
            }
            .height(ACTION_ROW_HEIGHT)
            .padding({ left: 6 })
            .alignItems(VerticalAlign.Center)
            .onClick(() => {
              this.toggleReplyLike(reply);
            });
          }
          .width('100%')
          .height(ACTION_ROW_HEIGHT)
          .alignItems(VerticalAlign.Center);
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start);
      }
      .width('100%')
      .alignItems(VerticalAlign.Top);
    }
    .width('100%')
    .padding({ left: SHEET_PADDING, right: SHEET_PADDING, top: 10, bottom: 10 });
  }

  /** 回复列表末尾状态行：加载中 / 失败重试 / 点击加载更多 / 没有更多 / 暂无回复（PuraPily footer 44） */
  @Builder
  listFooter() {
    Row() {
      if (this.loading) {
        LoadingProgress()
          .width(16)
          .height(16)
          .color(Theme.colors().primary)
          .margin({ right: 6 });
      }
      Text(this.footerText())
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textHint)
        .maxLines(1);
    }
    .width('100%')
    .height(LIST_FOOTER_HEIGHT)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .onClick(() => {
      if (this.footerActionable()) {
        this.retryLoad();
      }
    });
  }

  /** 评论详情列表：原评论卡 → 8 高 spacer → 相关回复标题行 → 回复项 → 底部状态行 */
  @Builder
  replyList() {
    List({ scroller: this.listScroller }) {
      ListItem() {
        this.rootCommentCard();
      }
      ListItem() {
        Column().width('100%').height(8);
      }
      ListItem() {
        this.repliesSummaryRow();
      }
      ForEach(this.displayReplies(), (reply: VideoComment, index: number) => {
        ListItem() {
          Column() {
            this.replyItem(reply);
            if (index < this.replies.length - 1) {
              Row()
                .width('100%')
                .height(0.5)
                .backgroundColor(Theme.colors().divider);
            }
          }
          .width('100%');
        }
      }, (reply: VideoComment) => commentKey(reply));
      ListItem() {
        this.listFooter();
      }
    }
    .width('100%')
    .layoutWeight(1)
    .constraintSize({ minHeight: 0 })
    .scrollBar(BarState.Off)
    .edgeEffect(EdgeEffect.Spring)
    // 悬浮输入条盖在列表底部：滚动内容末尾预留输入条高度 + 呼吸，最后一条回复不被遮挡
    .contentEndOffset(this.inputEntryHeight + 12)
    .onReachEnd(() => {
      this.onListReachEnd();
    });
  }

  /** 回复目标 chip：「回复 @xxx ×」整块可点，点击取消回复目标（草稿保留） */
  @Builder
  replyTargetChip() {
    Row() {
      Text('回复 @' + this.replyTargetName)
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().primary)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
        .layoutWeight(1);
      Image($r('app.media.ic_close'))
        .width(11)
        .height(11)
        .fillColor(Theme.colors().primary)
        .margin({ left: 6 });
    }
    .height(REPLY_CHIP_HEIGHT)
    .constraintSize({ maxWidth: '72%' })
    .padding({ left: 10, right: 8 })
    .borderRadius(REPLY_CHIP_HEIGHT / 2)
    .backgroundColor(Theme.colors().primaryContainer)
    .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
    .onClick(() => {
      this.cancelReplyTarget();
    });
  }

  /** 悬浮输入条右侧发送按钮：聚焦 / 有内容时才出现（空内容 0.4 透明禁用，发送中「发送中」） */
  @Builder
  sendButton() {
    Button() {
      if (this.sending) {
        Row({ space: 3 }) {
          LoadingProgress()
            .width(12)
            .height(12)
            .color(Theme.colors().onPrimary);
          Text('发送中')
            .fontSize(SEND_FONT_SIZE)
            .fontColor(Theme.colors().onPrimary)
            .maxLines(1);
        }
      } else {
        Text('发送')
          .fontSize(SEND_FONT_SIZE)
          .fontColor(Theme.colors().onPrimary)
          .maxLines(1);
      }
    }
    .constraintSize({ minWidth: SEND_MIN_WIDTH, minHeight: SEND_HEIGHT })
    .height(SEND_HEIGHT)
    .padding({ left: 12, right: 12 })
    .flexShrink(0)
    .borderRadius(SEND_RADIUS)
    .backgroundColor(Theme.colors().primary)
    .opacity(this.canSend() ? 1 : 0.4)
    .enabled(this.canSend())
    .margin({ left: 6 })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
    .onClick(() => {
      this.submit();
    });
  }

  /**
   * PuraPily FloatingCommentEntry 式悬浮输入条：
   * 底部一条悬浮圆角输入条（「写回复…」/「回复 @xxx…」placeholder、左侧无图标、
   * 右侧发送按钮在聚焦 / 有内容时出现）；点整条即聚焦弹键盘，输入条随 1~4 行自适应长高。
   */
  @Builder
  floatingInputEntry() {
    Column() {
      if (this.replyTargetName.length > 0) {
        Row() {
          this.replyTargetChip();
        }
        .width('100%')
        .padding({ left: 2, bottom: 6 })
        .justifyContent(FlexAlign.Start);
      }
      Row() {
        TextArea({ placeholder: this.placeholderText(), text: this.inputText })
          .id('replyPanelInput')
          .placeholderColor(Theme.colors().textHint)
          .placeholderFont({ size: INPUT_FONT_SIZE })
          .caretColor(Theme.colors().primary)
          .fontColor(Theme.colors().textPrimary)
          .fontSize(INPUT_FONT_SIZE)
          .lineHeight(INPUT_LINE_HEIGHT)
          .maxLines(INPUT_TEXT_MAX_LINES)
          .maxLength(2000)
          .constraintSize({ minHeight: INPUT_TEXT_MIN_HEIGHT, maxHeight: INPUT_TEXT_MAX_HEIGHT })
          .backgroundColor(Color.Transparent)
          .padding({ left: 2, right: 2, top: 2, bottom: 2 })
          .layoutWeight(1)
          .enabled(!this.sending)
          .onChange((value: string) => {
            this.inputText = value;
          })
          .onFocus(() => {
            this.inputFocused = true;
            this.onInputFocusChange(true);
          })
          .onBlur(() => {
            this.inputFocused = false;
            this.onInputFocusChange(false);
          });
        if (this.showSendButton()) {
          this.sendButton();
        }
      }
      .width('100%')
      .padding({ left: 12, right: this.showSendButton() ? 6 : 12, top: 7, bottom: 7 })
      .borderRadius(INPUT_RADIUS)
      .backgroundColor(Glass.withAlpha(Theme.colors().chipTint, Theme.isDark() ? 0.94 : 0.86))
      .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
      .alignItems(VerticalAlign.Center)
      .onClick(() => {
        this.focusInput();
      });
    }
    .width('100%')
    .padding({
      left: SHEET_PADDING,
      right: SHEET_PADDING,
      top: 6,
      bottom: this.keyboardHeight > 0 ? 10 : this.navBarHeight + 10
    })
    .onAreaChange((_old: Area, area: Area) => {
      const height: number = Number(area.height);
      if (height > 0 && Math.abs(height - this.inputEntryHeight) > 0.5) {
        this.inputEntryHeight = height;
      }
    });
  }

  /** 未登录：悬浮输入条位置显示「登录后参与回复」+ 去登录（与评论区其它回复入口一致） */
  @Builder
  loginEntry() {
    Row() {
      Text('登录后参与回复')
        .fontSize(Dimens.captionSize)
        .fontColor(Theme.colors().textSecondary)
        .layoutWeight(1);
      Button('去登录')
        .fontSize(12)
        .height(32)
        .borderRadius(16)
        .backgroundColor(Theme.colors().primary)
        .fontColor(Theme.colors().onPrimary)
        .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
        .onClick(() => {
          Router.openLogin();
        });
    }
    .width('100%')
    .padding({ left: 14, right: 8, top: 6, bottom: 6 })
    .borderRadius(INPUT_RADIUS)
    .backgroundColor(Glass.withAlpha(Theme.colors().chipTint, Theme.isDark() ? 0.94 : 0.86))
    .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
    .alignItems(VerticalAlign.Center)
    .margin({
      left: SHEET_PADDING,
      right: SHEET_PADDING,
      bottom: this.keyboardHeight > 0 ? 10 : this.navBarHeight + 10
    });
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        this.sheetHeader();
        Divider()
          .color(Theme.colors().divider)
          .strokeWidth(0.5);
        this.replyList();
      }
      .width('100%')
      .height('100%');

      if (this.loggedIn) {
        this.floatingInputEntry();
      } else {
        this.loginEntry();
      }
    }
    .width('100%')
    .height(this.sheetHeight())
    .backgroundColor(Theme.colors().cardBg)
    // 只有顶部两个圆角（底部贴评论内容区底边，直角）
    .borderRadius({
      topLeft: SHEET_TOP_RADIUS,
      topRight: SHEET_TOP_RADIUS,
      bottomLeft: 0,
      bottomRight: 0
    })
    .clip(true)
    // 标题行拖拽时的实时下移（打开 / 关闭的整段位移动画由父页面外层容器负责，两者叠加）
    .translate({ x: 0, y: this.dragDy });
  }
}
