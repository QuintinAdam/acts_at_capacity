// Optional Stimulus controller for progressive enhancement of the
// acts_at_capacity calendar frame. Works seamlessly without Stimulus.
import { Controller } from "@hotwired/stimulus"

export default class extends Controller {
  connect() {
    this.clearBusy()
  }

  markBusy() {
    this.element.dataset.busy = "true"
  }

  clearBusy() {
    delete this.element.dataset.busy
  }
}
