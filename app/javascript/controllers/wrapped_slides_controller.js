import { Controller } from "@hotwired/stimulus";

// One slide at a time, with dot/arrow/keyboard/swipe navigation. It advances
// on its own until someone hovers, focuses inside, or touches the deck.
export default class extends Controller {
  static targets = ["slide", "counter", "dot", "previous", "next"];

  connect() {
    this.pauses = new Set();
    this.show(0);
  }

  disconnect() {
    clearTimeout(this.timer);
  }

  previous() {
    this.show(this.index - 1, true);
  }

  next() {
    this.show(this.index + 1, true);
  }

  goTo({ params: { index } }) {
    this.show(index, true);
  }

  navigate(event) {
    if (event.metaKey || event.ctrlKey || event.altKey) return;
    if (event.target.closest("input, textarea, select, [contenteditable]"))
      return;
    if (event.key === "ArrowRight") this.next();
    if (event.key === "ArrowLeft") this.previous();
  }

  touchStart(event) {
    this.pause("touch"); // touching pauses for good: they're reading
    this.touchX = event.target.closest(".wrapped-page__table-wrap")
      ? null
      : event.changedTouches[0].screenX;
  }

  touchEnd(event) {
    if (this.touchX == null) return;
    const deltaX = event.changedTouches[0].screenX - this.touchX;
    if (Math.abs(deltaX) >= 50) deltaX < 0 ? this.next() : this.previous();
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

  show(index, focus = false) {
    const last = this.slideTargets.length - 1;
    this.index = Math.max(0, Math.min(index, last));
    const pad = (n) => String(n).padStart(2, "0");

    this.slideTargets.forEach((slide, i) => (slide.hidden = i !== this.index));
    this.dotTargets.forEach((dot, i) => {
      dot.classList.toggle("wrapped-page__dot--active", i === this.index);
      dot.setAttribute("aria-current", i === this.index ? "step" : "false");
    });
    this.counterTarget.textContent = `${pad(this.index + 1)} / ${pad(last + 1)}`;
    this.previousTarget.disabled = this.index === 0;
    this.nextTarget.disabled = this.index === last;

    if (focus) {
      const heading = this.slideTargets[this.index].querySelector("h1, h2");
      heading.tabIndex = -1;
      heading.focus({ preventScroll: true });
    }
    this.schedule();
  }

  pause(reason) {
    this.pauses.add(reason);
    clearTimeout(this.timer);
  }

  resume(reason) {
    this.pauses.delete(reason);
    this.schedule();
  }

  schedule() {
    clearTimeout(this.timer);
    const reducedMotion = matchMedia(
      "(prefers-reduced-motion: reduce)",
    ).matches;
    if (
      this.pauses.size ||
      reducedMotion ||
      this.index === this.slideTargets.length - 1
    )
      return;
    this.timer = setTimeout(() => this.show(this.index + 1), 7000);
  }
}
