import { Controller } from "@hotwired/stimulus";

const AUTO_ADVANCE_MS = 7000;
const SWIPE_THRESHOLD_PX = 50;

// Presents the Wrapped slides as a deck: one visible slide at a time, with
// dot/arrow/keyboard/swipe navigation. Slides are hidden rather than
// translated so only the active one is in the accessibility tree.
//
// The deck advances on its own until someone hovers, focuses inside, or
// touches it. Touching pauses it for good: they're reading at their own pace.
export default class extends Controller {
  static targets = ["slide", "counter", "dot", "previous", "next"];

  connect() {
    this.activeIndex = 0;
    this.pauses = new Set();
    this.show(0);
  }

  disconnect() {
    this.stopAutoAdvance();
  }

  previous() {
    this.show(this.activeIndex - 1, { focus: true });
  }

  next() {
    this.show(this.activeIndex + 1, { focus: true });
  }

  goTo({ params: { index } }) {
    this.show(index, { focus: true });
  }

  navigate(event) {
    if (
      event.defaultPrevented ||
      event.metaKey ||
      event.ctrlKey ||
      event.altKey
    )
      return;
    if (event.target.closest("input, textarea, select, [contenteditable]"))
      return;

    if (event.key === "ArrowRight") {
      event.preventDefault();
      this.next();
    } else if (event.key === "ArrowLeft") {
      event.preventDefault();
      this.previous();
    }
  }

  touchStart(event) {
    this.pause("touch");
    // Tables scroll sideways, so swiping inside one shouldn't change slides.
    this.touchStartX = event.target.closest(".wrapped-page__table-wrap")
      ? null
      : event.changedTouches[0].screenX;
  }

  touchEnd(event) {
    if (this.touchStartX == null) return;

    const deltaX = event.changedTouches[0].screenX - this.touchStartX;
    this.touchStartX = null;

    if (deltaX <= -SWIPE_THRESHOLD_PX) this.next();
    else if (deltaX >= SWIPE_THRESHOLD_PX) this.previous();
  }

  pointerEnter(event) {
    if (event.pointerType !== "touch") this.pause("hover");
  }

  pointerLeave(event) {
    if (event.pointerType !== "touch") this.resume("hover");
  }

  focusIn() {
    this.pause("focus");
  }

  focusOut(event) {
    if (!this.element.contains(event.relatedTarget)) this.resume("focus");
  }

  // private

  show(index, { focus = false } = {}) {
    const lastIndex = this.slideTargets.length - 1;
    this.activeIndex = Math.max(0, Math.min(index, lastIndex));

    this.slideTargets.forEach((slide, i) => {
      slide.hidden = i !== this.activeIndex;
    });

    this.dotTargets.forEach((dot, i) => {
      const active = i === this.activeIndex;
      dot.classList.toggle("wrapped-page__dot--active", active);
      dot.setAttribute("aria-current", active ? "step" : "false");
    });

    this.counterTarget.textContent = `${this.pad(this.activeIndex + 1)} / ${this.pad(lastIndex + 1)}`;
    this.setDisabled(this.previousTarget, this.activeIndex === 0);
    this.setDisabled(this.nextTarget, this.activeIndex === lastIndex);

    const slide = this.slideTargets[this.activeIndex];
    slide.scrollTop = 0;

    if (focus) {
      const heading = slide.querySelector("h1, h2");
      heading.setAttribute("tabindex", "-1");
      heading.focus({ preventScroll: true });
    }

    this.scheduleAutoAdvance();
  }

  pause(reason) {
    this.pauses.add(reason);
    this.stopAutoAdvance();
  }

  resume(reason) {
    this.pauses.delete(reason);
    this.scheduleAutoAdvance();
  }

  scheduleAutoAdvance() {
    this.stopAutoAdvance();

    const onLastSlide = this.activeIndex === this.slideTargets.length - 1;
    const reducedMotion = window.matchMedia(
      "(prefers-reduced-motion: reduce)",
    ).matches;
    if (this.pauses.size > 0 || onLastSlide || reducedMotion) return;

    // No focus move: moving focus here would pause the timer every slide.
    this.autoAdvanceTimer = setTimeout(
      () => this.show(this.activeIndex + 1),
      AUTO_ADVANCE_MS,
    );
  }

  stopAutoAdvance() {
    clearTimeout(this.autoAdvanceTimer);
  }

  setDisabled(button, disabled) {
    button.disabled = disabled;
    button.classList.toggle("action-btn--disabled", disabled);
  }

  pad(number) {
    return String(number).padStart(2, "0");
  }
}
