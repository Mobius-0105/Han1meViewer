/**
 * 评论输入条（PuraPily CommentInputBar 的编辑器式布局；本工程独立实现，不复制其代码）。
 *
 * 两种形态（由 material 决定「谁画底板」；material=true 时底板由 VideoPage 的材质面板承载）：
 *
 * 1）二级编辑器模式（material=true，评论 Tab 点开一级触发条后、在输入法上方弹出的弹层）：**
 *    - 永远展开：TextArea **两行高度**（52 = 2 × 22 行高 + 上下各 4）
 *      + 下方 48 高工具栏，整条 100（PuraPily CommentInputBar 的「编辑区 + 工具栏」结构）；
 *    - TextArea maxLines(4)：继续输入 / 已有换行超出两行后在框内滚动，不再撑高整条；
 *    - 工具栏：左侧「回复 @xxx ×」chip（有回复目标时）或评论数小字（父页面传了才渲染），
 *      `Blank()`，右侧「发布」按钮（14 号白字 / minWidth 64 / 高 32 / 圆角 18 / primary 底；
 *      空内容或发送中 opacity 0.4 + disabled，发送中显示转圈 +「发布中」）；
 *    - autoFocus=true（父页面固定传）时挂载即请求焦点拉起键盘：二级输入框的唯一入口就是点一级
 *      触发条，所以打开就该让用户直接打字；请求带重试（弹层滑入动画 / 焦点作用域未就绪时也能拉起）；
 *    - 底板（材质 / 圆角 / 描边）由 VideoPage 的 GlassCapsule 承载，高度读 onHeightChange 回传的 100，
 *      本组件保持透明只负责内容；
 *    - 键盘收起由父页面处理（keyboardHeight 归零 → 关闭二级输入框并卸载本组件），
 *      本组件不再自行「收回单行」。
 *
 * 2）标准模式（material=false，CommentSection.standardBody 里的固定输入条）：
 *    - 沿用旧行为：未聚焦单行 48（草稿非空时右侧紧凑「发布」胶囊）、聚焦两行 + 工具栏 100，
 *      失焦 / 键盘收起（keyboardHeight 先弹起再归零兜底）收回单行；
 *    - 自己画 chipTint 底 + 1vp 描边 + 22 圆角底板（不再依赖父页面）。
 *
 * 发送清空（对齐 PuraPily「onSend 返回 true 才 clearAll」）：
 *  - material 模式：点「发布」只把文本交给父页面，**不清空草稿**；父页面（VideoPage）在
 *    CommentSection 确认发送成功后调用 ctrl.clearDraft()，失败路径不调用 → 草稿保留、可直接重试。
 *    发送中由父页面下发的 sending 禁用输入与按钮（不允许在提交中改内容）。
 *  - 标准模式（CommentSection 底部输入条）：发送成功状态在 CommentSection 内部，没有回传通道
 *    （该路径当前 App 不渲染），保持旧的「回调前清空」行为，接口不破坏。
 *
 * 高度回传（material 模式）：onHeightChange 把固定高度 100 交给 VideoPage，
 * 材质底板 / 列表底部留白 / 键盘上抬都读它；只在真正变化时父页面才更新状态，避免无意义重绘。
 */

import { Theme, Dimens } from '../../common/Theme';
import { Glass } from '../../common/Glass';

/**
 * 悬浮评论输入条控制器（PuraPily 的 CommentInputBarCtrl 同款思路）：
 * 父页面在「确实发送成功」之后调用 clearDraft()，只有成功才清空草稿。
 *
 * 为什么用控制器而不是改 onSend 签名：
 *  - onSend / onCancelReply / onFocusChange 是与 CommentSection 共用的稳定接口，
 *    CommentSection 里还有一处标准模式调用点不能改；
 *  - 成功与否只有真正提交的 CommentSection 知道，父页面通过它的结果回调判定成功后再清空，
 *    把「清空」这个动作显式化，失败路径天然保留内容。
 */
export class CommentComposerCtrl {
  /** 真正的清空实现：由 CommentInputBar 在 aboutToAppear 绑定、aboutToDisappear 解绑 */
  private clearImpl: () => void = () => {
  };

  bindImpl(impl: () => void): void {
    this.clearImpl = impl;
  }

  /** 解绑（组件销毁后父页面再调 clearDraft 不会碰到已销毁实例） */
  unbind(): void {
    this.clearImpl = () => {
    };
  }

  /** 发送成功后清空草稿（失败路径不要调用，内容会保留） */
  clearDraft(): void {
    try {
      this.clearImpl();
    } catch (e) {
      // 组件已销毁：忽略，不能因为清空失败影响发送结果处理
    }
  }
}

/** 输入条圆角（二级编辑器 22 / 标准模式聚焦两行 22；单行胶囊圆角由视频页单行态画） */
const INPUT_RADIUS: number = 22;
/** 输入区字号（PuraPily editorContent 16 号）与行高 */
const EDITOR_FONT_SIZE: number = 16;
const EDITOR_LINE_HEIGHT: number = 22;
/** 输入区左右内边距（PuraPily 输入区左右 12） */
const EDITOR_PADDING_H: number = 12;
/** TextArea 组件 id：autoFocus 时用焦点控制器按 id 请求焦点（与 PuraPily 'comment_rich_editor' 同思路） */
const EDITOR_ID: string = 'comment_input_editor';
/** autoFocus 首次请求焦点前的延时（等弹层挂载 + 焦点作用域就绪） */
const AUTO_FOCUS_FIRST_DELAY_MS: number = 80;
/** autoFocus 请求失败时的重试间隔 */
const AUTO_FOCUS_RETRY_MS: number = 60;
/** autoFocus 最多尝试次数（约 0.5s，覆盖弹层滑入 + 键盘拉起前的空窗） */
const AUTO_FOCUS_MAX_ATTEMPTS: number = 8;

/** 单行态整条高度：1 行 22 + 上下各 12 内边距 = 48（仅标准模式未聚焦） */
const SINGLE_LINE_HEIGHT: number = 48;
/** 单行态 TextArea 上下内边距（内容 22 居中） */
const SINGLE_PADDING_V: number = 12;
/** 单行态最多显示 1 行（超出部分在框内滚动） */
const SINGLE_MAX_LINES: number = 1;

/** 展开态输入区高度：2 行 44 + 上下各 4 = 52（二级编辑器固定这个高度） */
const FOCUSED_EDITOR_HEIGHT: number = 52;
/** 展开态 TextArea 上下内边距 */
const FOCUSED_PADDING_V: number = 4;
/** 二级编辑器最多显示行数：两行高度 + maxLines 4，超出后在框内滚动（不撑高弹层） */
const EDITOR_MAX_LINES: number = 4;
/** 标准模式聚焦态最多显示 2 行（继续输入在框内滚动） */
const FOCUSED_MAX_LINES: number = 2;

/** 工具栏高度（PuraPily 工具栏 Row 48） */
const TOOLBAR_HEIGHT: number = 48;
/** 展开态整条高度 = 输入区 52 + 工具栏 48 = 100（二级输入框弹层 / 材质底板高度） */
const FOCUSED_TOTAL_HEIGHT: number = FOCUSED_EDITOR_HEIGHT + TOOLBAR_HEIGHT;

/** 单行态右侧紧凑发布按钮：13 号字 / 高 32 / 圆角 16 / minWidth 52（仅标准模式未聚焦） */
const COMPACT_SEND_FONT_SIZE: number = 13;
const COMPACT_SEND_MIN_WIDTH: number = 52;
const COMPACT_SEND_HEIGHT: number = 32;
const COMPACT_SEND_RADIUS: number = 16;
const COMPACT_SEND_PADDING_H: number = 10;
/** 紧凑发布按钮与输入区之间的间距 */
const COMPACT_SEND_GAP: number = 8;

/** 发布按钮：14 号字 / minWidth 64 / 高 32 / 圆角 18（PuraPily「发布」按钮同款） */
const SEND_FONT_SIZE: number = 14;
const SEND_MIN_WIDTH: number = 64;
const SEND_HEIGHT: number = 32;
const SEND_RADIUS: number = 18;
/** 发布按钮左右内边距（PuraPily padding 12/6） */
const SEND_PADDING_H: number = 12;
const SEND_PADDING_V: number = 6;
/** 回复目标 chip：高 26（与工具栏 48 垂直居中）、圆角 13 */
const REPLY_CHIP_HEIGHT: number = 26;

/** 标准模式聚焦 / 失焦高度过渡时长（与页面其他 200ms 过渡同一节奏） */
const FOCUS_ANIM_MS: number = 200;

@Component
export struct CommentInputBar {
  @Prop placeholder: string = '说点什么…';
  /** 非空时为回复模式，工具栏左侧显示「回复 @xxx ×」chip */
  @Prop replyToName: string = '';
  @Prop sending: boolean = false;
  /**
   * 材质模式（二级编辑器）：输入条本身不画底板 / 发丝线，由父页面 VideoPage 的 GlassCapsule
   * 按 onHeightChange 回传的高度承载系统沉浸材质；此时整条固定「两行编辑区 + 工具栏」= 100。
   */
  @Prop material: boolean = false;
  /**
   * 出现时是否自动聚焦拉起键盘（仅 material 模式生效，父页面固定传 true）。
   * 二级输入框的唯一入口是点一级触发条，打开即让用户直接打字。
   */
  @Prop autoFocus: boolean = false;
  /**
   * 评论数（material 模式）：父页面可传评论总数，渲染在工具栏左侧的小字
   * （有回复目标时被 chip 顶替）。countLabel 同时提供时 countLabel 优先；
   * 都为 0 / 空时不渲染。
   */
  @Prop commentCount: number = 0;
  /** 评论数文案（material 模式，可选）：例如「评论 12」；空串时按 commentCount 兜底生成 */
  @Prop countLabel: string = '';
  /** 父页面持有：发送成功后调用 clearDraft() 才清空草稿（见 CommentComposerCtrl） */
  ctrl: CommentComposerCtrl = new CommentComposerCtrl();
  /** 发送回调（接口保持不变）：文本交给父页面，父页面在成功后才清空草稿 */
  onSend: (text: string) => void = () => {
  };
  onCancelReply: () => void = () => {
  };
  /**
   * 输入框焦点变化回调：页面据此切换「手动键盘避让 / 系统避让」。
   * 只在悬浮评论输入条（material 模式）用到，普通输入条保持默认空实现。
   */
  onFocusChange: (focused: boolean) => void = () => {
  };
  /**
   * material 模式：输入条实际高度回调（固定 100 = 编辑区 52 + 工具栏 48）。
   * 父页面据此调整二级输入框材质底板高度 / 评论列表底部留白，尺寸与输入条始终一致。
   */
  onHeightChange: (height: number) => void = () => {
  };
  @StorageLink('themeMode') themeMode: string = 'system';
  /** 草稿：发送失败 / 取消回复都保留，只有父页面确认成功后由 ctrl 清空 */
  @State text: string = '';
  /**
   * 全局键盘高度（vp，EntryAbility / VideoPage 写入 AppStorage）：
   * 只用于标准模式「键盘被系统收起、但 TextArea 不一定失焦」时兜底收回单行 ——
   * ArkUI 里系统收起输入法不保证触发 onBlur，仅靠 onBlur 可能停在「两行 + 工具栏」但键盘已消失。
   * 二级编辑器模式（material）由父页面监听 keyboardHeight 关闭弹层，这里不参与。
   */
  @StorageProp('keyboardHeight') @Watch('onKeyboardHeightChanged') keyboardHeight: number = 0;
  /** 本次聚焦期间是否见过键盘弹起（防聚焦瞬间 keyboardHeight 仍为 0 时误清焦点；仅标准模式） */
  private keyboardSeen: boolean = false;
  /**
   * 标准模式输入框是否聚焦：TextArea onFocus / onBlur 维护，布局按它切换单行 / 两行，
   * 切换用 animateTo(200ms, Curve.Friction) 做高度过渡。二级编辑器模式不使用（始终展开）。
   */
  @State focused: boolean = false;
  /** 组件是否已销毁（动画 onFinish / 焦点重试在销毁后触发时不再回调父页面） */
  private disposed: boolean = false;
  /** autoFocus 焦点重试定时器 id（-1 = 没有在重试） */
  private focusTimer: number = -1;
  /** autoFocus 已尝试请求焦点的次数 */
  private focusAttempt: number = 0;

  aboutToAppear(): void {
    this.disposed = false;
    // 绑定「发送成功才清空」：父页面（VideoPage）在确认提交成功后调用 ctrl.clearDraft()
    this.ctrl.bindImpl(() => {
      this.text = '';
    });
    if (this.material && this.autoFocus) {
      this.scheduleFocusRequest(AUTO_FOCUS_FIRST_DELAY_MS);
    }
  }

  aboutToDisappear(): void {
    this.disposed = true;
    this.stopFocusRetry();
    this.ctrl.unbind();
  }

  /** 当前形态整条高度：二级编辑器固定 100；标准模式单行 48 / 聚焦两行 100 */
  private composerHeight(): number {
    if (this.material) {
      return FOCUSED_TOTAL_HEIGHT;
    }
    return this.focused ? FOCUSED_TOTAL_HEIGHT : SINGLE_LINE_HEIGHT;
  }

  /** 当前是否展开（二级编辑器永远展开；标准模式由焦点驱动） */
  private isExpanded(): boolean {
    if (this.material) {
      return true;
    }
    return this.focused;
  }

  /** 把当前形态的目标高度回传给父页面（material 模式：材质底板 / 列表留白据此同步） */
  private reportHeight(): void {
    if (!this.material || this.disposed) {
      return;
    }
    this.onHeightChange(this.composerHeight());
  }

  /** 安排一次自动聚焦请求（delay 后执行；material + autoFocus 才生效） */
  private scheduleFocusRequest(delay: number): void {
    if (this.disposed || !this.material || !this.autoFocus) {
      return;
    }
    this.stopFocusRetry();
    this.focusTimer = setTimeout(() => {
      this.focusTimer = -1;
      this.requestEditorFocus();
    }, delay);
  }

  /**
   * 请求编辑区焦点（拉起键盘）：
   * 弹层刚挂载时焦点作用域可能还没就绪，requestFocus 会失败 —— 按 AUTO_FOCUS_RETRY_MS
   * 重试到成功（onFocus 里停掉重试）或达到最大次数，不无限空转。
   */
  private requestEditorFocus(): void {
    if (this.disposed || !this.material || !this.autoFocus || this.focused) {
      return;
    }
    try {
      this.getUIContext().getFocusController().requestFocus(EDITOR_ID);
    } catch (e) {
      // 预览器 / 无焦点控制器：继续按重试节奏尝试，最终由用户点输入区聚焦
    }
    this.focusAttempt = this.focusAttempt + 1;
    if (this.focusAttempt < AUTO_FOCUS_MAX_ATTEMPTS) {
      this.scheduleFocusRequest(AUTO_FOCUS_RETRY_MS);
    }
  }

  /** 停止 autoFocus 重试（已聚焦 / 组件销毁时） */
  private stopFocusRetry(): void {
    if (this.focusTimer !== -1) {
      clearTimeout(this.focusTimer);
      this.focusTimer = -1;
    }
  }

  /**
   * 标准模式：聚焦 / 失焦切换（200ms Friction 高度过渡）。
   */
  private animateFocus(next: boolean): void {
    animateTo({
      duration: FOCUS_ANIM_MS,
      curve: Curve.Friction,
      onFinish: () => {
        if (!next) {
          this.reportHeight();
        }
      }
    }, () => {
      this.focused = next;
    });
  }

  /**
   * 标准模式键盘高度变化兜底：聚焦期间「先见到键盘弹起（> 0）、再回到 0」= 键盘被系统收起。
   * 此时主动清焦点（触发 onBlur → 收回一行 + 通知 VideoPage 恢复系统避让），
   * 避免输入条停在两行态、键盘却已经不见了。二级编辑器模式交给父页面处理，这里直接返回。
   */
  onKeyboardHeightChanged(): void {
    if (this.material) {
      return;
    }
    if (this.keyboardHeight > 0) {
      if (this.focused) {
        this.keyboardSeen = true;
      }
      return;
    }
    if (!this.focused || !this.keyboardSeen) {
      return;
    }
    this.keyboardSeen = false;
    this.clearInputFocus();
  }

  /** 主动清焦点（预览器 / 低版本没有焦点控制器时忽略：不影响输入，等到真正失焦再收回） */
  private clearInputFocus(): void {
    try {
      this.getUIContext().getFocusController().clearFocus();
    } catch (e) {
      // 没有焦点控制器：忽略
    }
  }

  /** 工具栏左侧评论数文案：countLabel 优先，否则 commentCount > 0 时生成「评论 N」，都没有返回空串 */
  countText(): string {
    if (this.countLabel.length > 0) {
      return this.countLabel;
    }
    if (this.commentCount > 0) {
      return '评论 ' + this.commentCount;
    }
    return '';
  }

  /** 草稿是否有内容（控制发送按钮可用态） */
  canSend(): boolean {
    return !this.sending && this.text.trim().length > 0;
  }

  /**
   * 发送：material 模式不在回调前清空（成功才由父页面 clearDraft），
   * 标准模式沿用旧行为（成功状态在 CommentSection 内部，没有回传通道）。
   */
  private handleSend(): void {
    const content: string = this.text.trim();
    if (content.length === 0 || this.sending) {
      return;
    }
    if (!this.material) {
      this.text = '';
    }
    this.onSend(content);
  }

  /** 取消回复目标：只清目标，草稿保留（用户可能想改成发主评论） */
  private cancelReplyTarget(): void {
    this.onCancelReply();
  }

  /**
   * 输入区：16 号 TextArea。
   *  - 二级编辑器：固定两行高度 52、maxLines 4，超出在框内滚动（不改变弹层高度）；
   *  - 标准模式：整条高度 / 上下内边距随 focused 切换（单行 24 内容 + 上下 12；
   *    两行 44 内容 + 上下 4），由 animateTo 过渡；
   *  - 点击命中区域 = 整条输入区（高度含内边距），两级模式点任意位置都能聚焦。
   */
  @Builder
  editorField() {
    TextArea({ placeholder: this.placeholder, text: this.text })
      .placeholderColor(Theme.colors().textHint)
      .placeholderFont({ size: EDITOR_FONT_SIZE })
      .caretColor(Theme.colors().primary)
      .fontColor(Theme.colors().textPrimary)
      .fontSize(EDITOR_FONT_SIZE)
      .lineHeight(EDITOR_LINE_HEIGHT)
      .maxLines(this.material ? EDITOR_MAX_LINES : (this.focused ? FOCUSED_MAX_LINES : SINGLE_MAX_LINES))
      .maxLength(2000)
      .height(this.isExpanded() ? FOCUSED_EDITOR_HEIGHT : SINGLE_LINE_HEIGHT)
      .layoutWeight(1)
      .backgroundColor(Color.Transparent)
      .padding({
        left: 0,
        right: 0,
        top: this.isExpanded() ? FOCUSED_PADDING_V : SINGLE_PADDING_V,
        bottom: this.isExpanded() ? FOCUSED_PADDING_V : SINGLE_PADDING_V
      })
      .id(EDITOR_ID)
      .defaultFocus(this.material && this.autoFocus)
      .enabled(!this.sending)
      .onFocus(() => {
        // 先停 autoFocus 重试，再通知父页面切键盘避让
        this.stopFocusRetry();
        this.focusAttempt = 0;
        this.keyboardSeen = false;
        this.onFocusChange(true);
        if (!this.material) {
          this.animateFocus(true);
        }
      })
      .onBlur(() => {
        this.keyboardSeen = false;
        this.onFocusChange(false);
        if (!this.material) {
          this.animateFocus(false);
        }
      })
      .onChange((value: string) => {
        this.text = value;
      });
  }

  /**
   * 标准模式单行态右侧紧凑发布按钮（只有草稿非空时出现；发送中显示小转圈）：
   * 13 号白字 / 高 32 / 圆角 16 / minWidth 52 / primary 底。二级编辑器模式不显示（工具栏里有发布）。
   */
  @Builder
  compactSendButton() {
    Button() {
      if (this.sending) {
        LoadingProgress()
          .width(14)
          .height(14)
          .color(Theme.colors().onPrimary);
      } else {
        Text('发布')
          .fontSize(COMPACT_SEND_FONT_SIZE)
          .fontColor(Theme.colors().onPrimary)
          .maxLines(1);
      }
    }
    .height(COMPACT_SEND_HEIGHT)
    .constraintSize({ minWidth: COMPACT_SEND_MIN_WIDTH })
    .padding({ left: COMPACT_SEND_PADDING_H, right: COMPACT_SEND_PADDING_H, top: 0, bottom: 0 })
    .margin({ left: COMPACT_SEND_GAP })
    .flexShrink(0)
    .backgroundColor(Theme.colors().primary)
    .borderRadius(COMPACT_SEND_RADIUS)
    .enabled(!this.sending)
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
    .onClick(() => {
      this.handleSend();
    });
  }

  /** 回复目标 chip：点整块 chip 取消回复（不提供额外小按钮，热区更大） */
  @Builder
  replyTargetChip() {
    Row() {
      Text('回复 @' + this.replyToName)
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
    .constraintSize({ maxWidth: '64%' })
    .padding({ left: 10, right: 8 })
    .borderRadius(REPLY_CHIP_HEIGHT / 2)
    .backgroundColor(Theme.colors().primaryContainer)
    .border({ width: Glass.borderWidth(), color: Theme.colors().glassBorder })
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.94 })
    .onClick(() => {
      this.cancelReplyTarget();
    });
  }

  /** 发布按钮：14 号白字 / minWidth 64 / 高 32 / 圆角 18 / primary 底；空内容或发送中 0.4 透明禁用 */
  @Builder
  publishButton() {
    Button() {
      if (this.sending) {
        Row({ space: 4 }) {
          LoadingProgress()
            .width(14)
            .height(14)
            .color(Theme.colors().onPrimary);
          Text('发布中')
            .fontSize(SEND_FONT_SIZE)
            .fontColor(Theme.colors().onPrimary)
            .maxLines(1);
        }
      } else {
        Text('发布')
          .fontSize(SEND_FONT_SIZE)
          .fontColor(Theme.colors().onPrimary)
          .maxLines(1);
      }
    }
    .padding({ left: SEND_PADDING_H, right: SEND_PADDING_H, top: SEND_PADDING_V, bottom: SEND_PADDING_V })
    .constraintSize({ minWidth: SEND_MIN_WIDTH, minHeight: SEND_HEIGHT })
    .height(SEND_HEIGHT)
    .flexShrink(0)
    .backgroundColor(Theme.colors().primary)
    .borderRadius(SEND_RADIUS)
    .opacity(this.canSend() ? 1 : 0.4)
    .enabled(this.canSend())
    .clickEffect({ level: ClickEffectLevel.LIGHT, scale: 0.92 })
    .onClick(() => {
      this.handleSend();
    });
  }

  /** 工具栏 Row（高 48）：左侧回复目标 chip / 评论数小字 + Blank + 右侧发布按钮 */
  @Builder
  composerToolbar() {
    Row() {
      if (this.replyToName.length > 0) {
        this.replyTargetChip();
      } else if (this.countText().length > 0) {
        Text(this.countText())
          .fontSize(Dimens.captionSize)
          .fontColor(Theme.colors().textHint)
          .maxLines(1)
          .constraintSize({ maxWidth: 120 });
      }
      Blank();
      this.publishButton();
    }
    .width('100%')
    .height(TOOLBAR_HEIGHT)
    .padding({ left: 12, right: 12 })
    .alignItems(VerticalAlign.Center);
  }

  /**
   * 工具栏占位：始终在布局里，高度 0↔48 + 透明度 0↔1 随展开态过渡（标准模式聚焦切换用），
   * 这样整条高度从 48 平滑长到 100（用条件渲染的话工具栏会瞬间出现、整条先跳高再动画）。
   * 二级编辑器模式永远展开：高度 48 + 完全可点。
   */
  @Builder
  toolbarSlot() {
    Column() {
      this.composerToolbar();
    }
    .width('100%')
    .height(this.isExpanded() ? TOOLBAR_HEIGHT : 0)
    .opacity(this.isExpanded() ? 1 : 0)
    .clip(true)
    .hitTestBehavior(this.isExpanded() ? HitTestMode.Default : HitTestMode.None);
  }

  /** 输入行：TextArea 铺满，标准模式单行态草稿非空时右侧追加紧凑发布按钮（展开态不显示，工具栏里有发布） */
  @Builder
  editorRow() {
    Row() {
      this.editorField();
      if (!this.isExpanded() && this.text.trim().length > 0) {
        this.compactSendButton();
      }
    }
    .width('100%')
    .height(this.isExpanded() ? FOCUSED_EDITOR_HEIGHT : SINGLE_LINE_HEIGHT)
    .padding({ left: EDITOR_PADDING_H, right: this.isExpanded() ? EDITOR_PADDING_H : 8 })
    .alignItems(VerticalAlign.Center);
  }

  build() {
    // 根容器固定为 Column：ArkTS 要求 build() 只有一个根节点
    Column() {
      this.editorRow();
      this.toolbarSlot();
    }
    .width('100%')
    // 标准模式：自己画 PuraPily 圆角底板（chipTint 底 + 1vp 描边 + 22 圆角）；
    // 材质模式：底板由 VideoPage 的 GlassCapsule 承载（高度经 onHeightChange 回传），这里保持透明
    .backgroundColor(this.material
      ? Color.Transparent
      : Glass.withAlpha(Theme.colors().chipTint, Theme.isDark() ? 0.9 : 0.72))
    .backgroundBlurStyle(this.material ? BlurStyle.NONE : Glass.CHIP_BLUR)
    .border({
      width: this.material ? 0 : Glass.borderWidth(),
      color: Theme.colors().glassBorder
    })
    .borderRadius(INPUT_RADIUS)
    .padding(this.material ? { left: 0, right: 0, top: 0, bottom: 0 } : {
      left: Dimens.pagePadding,
      right: Dimens.pagePadding,
      top: 8,
      bottom: 8
    })
    .onAppear(() => {
      // material 模式：挂载即把固定高度 100 交给父页面，材质底板第一帧就与内容同高
      this.reportHeight();
    })
    .onAreaChange((_old: Area, area: Area) => {
      // material 模式：把输入条实际高度（固定 100）交给父页面，
      // 二级输入框材质底板 / 列表留白与输入条尺寸始终一致。
      // 只在「实测高度等于目标高度」（布局已落定）时回传，避免过渡中间值让父页面反复重建材质宿主。
      if (!this.material) {
        return;
      }
      const height: number = Number(area.height);
      const target: number = this.composerHeight();
      if (height > 0 && Math.abs(height - target) <= 0.5) {
        this.onHeightChange(target);
      }
    });
  }
}
