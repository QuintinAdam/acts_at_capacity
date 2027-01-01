// Optional Stimulus controller for progressive enhancement of the
// acts_at_capacity calendar frame. Works seamlessly without Stimulus.
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.clearBusy()
    this._onClear = () => this.clearBusy()
    document.addEventListener("turbo:submit-end", this._onClear)
    document.addEventListener("turbo:fetch-request-error", this._onClear)
  }

  disconnect() {
    if (this._onClear) {
      document.removeEventListener("turbo:submit-end", this._onClear)
      document.removeEventListener("turbo:fetch-request-error", this._onClear)
    }
  }

  markBusy() {
    this.element.dataset.busy = "true"
  }

  clearBusy() {
    delete this.element.dataset.busy
  }
}
