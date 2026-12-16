// The canvas is the only visible UI. Native, transparent form elements let
// the browser provide IME, clipboard events, mobile keyboards and accessibility.
const roles = {
    Button: "button", Link: "link", CheckBox: "checkbox", Switch: "switch",
    RadioButton: "radio", Slider: "slider", SpinButton: "spinbutton",
    TextInput: "textbox", MultilineTextInput: "textbox", PasswordInput: "textbox",
    SearchInput: "searchbox", Heading: "heading", Tab: "tab", TabList: "tablist",
    MenuItem: "menuitem", ComboBox: "combobox", ProgressIndicator: "progressbar",
    Meter: "meter", Image: "img", ColorWell: "button", ScrollView: "region",
    List: "list", ListItem: "listitem", Group: "group",
};

export function reportError(canvas, message) {
    console.error("rust-glass", message);
    canvas.dispatchEvent(new CustomEvent("rust-glass-error", { detail: String(message) }));
}

function modifiers(e) {
    return +e.shiftKey | e.ctrlKey << 1 | e.altKey << 2 | (e.ctrlKey || e.metaKey) << 3;
}

function control(node) {
    const text = node.role.endsWith("Input");
    const numeric = node.role === "Slider" || node.role === "SpinButton";
    const tag = node.role === "MultilineTextInput" ? "textarea" : text || numeric ? "input" : "div";
    const el = document.createElement(tag);
    if (text) {
        if (tag === "input") el.type = node.role === "PasswordInput" ? "password" : "text";
        el.autocomplete = "off";
        el.spellcheck = false;
    } else if (numeric) {
        el.type = node.role === "Slider" ? "range" : "number";
    }
    el.dataset.id = node.id;
    el.dataset.role = node.role;
    el.tabIndex = -1;
    if (roles[node.role]) el.setAttribute("role", roles[node.role]);
    el.style.cssText = "position:absolute;margin:0;padding:0;border:0;font-size:16px;box-sizing:border-box";
    return el;
}

function aria(el, key, value) {
    if (value == null) el.removeAttribute("aria-" + key);
    else if (el.getAttribute("aria-" + key) !== String(value)) el.setAttribute("aria-" + key, value);
}

function place(el, rect, scale) {
    const { min, max } = rect;
    el.style.left = min.x * scale + "px";
    el.style.top = min.y * scale + "px";
    el.style.width = Math.max(1, (max.x - min.x) * scale) + "px";
    el.style.height = Math.max(1, (max.y - min.y) * scale) + "px";
}

export class WebHandle {
    constructor(canvas, title, minWidth, minHeight, limit) {
        this.canvas = canvas;
        this.minWidth = minWidth;
        this.minHeight = minHeight;
        this.limit = limit;
        this.scale = 1;
        this.abort = new AbortController();
        this.controls = new Map();
        this.tree = document.createElement("div");
        this.tree.setAttribute("role", "application");
        this.tree.setAttribute("aria-label", title);
        this.tree.style.cssText = "position:fixed;opacity:0;pointer-events:none;overflow:hidden";
    }

    start(host, visible) {
        this.host = host;
        const { canvas, tree } = this;
        const listen = (target, type, fn, options) =>
            target.addEventListener(type, fn, { ...options, signal: this.abort.signal });
        this.saved = [canvas.getAttribute("tabindex"), canvas.style.touchAction,
            canvas.style.cursor, canvas.style.visibility];
        canvas.tabIndex = 0;
        canvas.style.touchAction = "none";
        if (!visible) this.setVisible(false);
        canvas.after(tree);

        const wake = () => this.wake();
        this.observer = new ResizeObserver(wake);
        this.observer.observe(canvas);
        listen(window, "resize", wake);
        listen(window, "scroll", () => this.alignTree(canvas.getBoundingClientRect()), { capture: true });
        listen(document, "visibilitychange", wake);
        const watchScale = () => {
            listen(matchMedia("(resolution: " + devicePixelRatio + "dppx)"), "change", watchScale, { once: true });
            wake();
        };
        watchScale();

        const send = (kind, x = 0, y = 0, text = "", mods = 255) => {
            host.input(kind, x, y, text, mods);
            wake();
        };
        const position = e => {
            const box = canvas.getBoundingClientRect();
            const x = (e.clientX - box.left) / this.scale;
            const y = (e.clientY - box.top) / this.scale;
            send("move", x, y, "", modifiers(e));
        };
        listen(canvas, "pointermove", e => {
            if (!e.isPrimary) return;
            const pan = this.pan;
            if (!pan) return position(e);
            const dx = e.clientX - pan.x;
            const dy = e.clientY - pan.y;
            if (!pan.moved && Math.hypot(dx, dy) < 6) return;
            pan.moved = true;
            pan.x = e.clientX;
            pan.y = e.clientY;
            send("scroll", pan.axes & 1 ? dx / this.scale : 0, pan.axes & 2 ? dy / this.scale : 0);
        });
        listen(canvas, "pointerdown", e => {
            if (!e.isPrimary || (e.button !== 0 && e.button !== 2)) return;
            e.preventDefault();
            this.leaveAfterRelease = 0;
            position(e);
            canvas.setPointerCapture(e.pointerId);
            this.pan = null;
            if (e.pointerType === "touch" && e.button === 0) {
                const box = canvas.getBoundingClientRect();
                const axes = host.touch_axes((e.clientX - box.left) / this.scale, (e.clientY - box.top) / this.scale);
                if (axes) {
                    this.pan = { axes, x: e.clientX, y: e.clientY };
                    this.focus(canvas);
                    return;
                }
            }
            // Mobile browsers require focus inside a trusted gesture.
            const field = [...this.controls.values()].reverse().find(el => {
                if (!el.dataset.role.endsWith("Input")) return false;
                const r = el.getBoundingClientRect();
                return e.clientX >= r.left && e.clientX <= r.right && e.clientY >= r.top && e.clientY <= r.bottom;
            });
            this.focus(field || canvas);
            send(e.button === 0 ? "down" : "secondary");
        });
        listen(canvas, "pointerup", e => {
            if (!e.isPrimary || e.button !== 0) return;
            const pan = this.pan;
            this.pan = null;
            if (pan?.moved) return send("leave");
            position(e);
            if (pan) send("down");
            send("up");
            if (e.pointerType === "touch") this.leaveAfterRelease = 2;
        });
        listen(canvas, "pointercancel", e => {
            if (!e.isPrimary) return;
            this.pan = null;
            send("move", -1e6, -1e6);
            send("up");
            this.leaveAfterRelease = 2;
        });
        listen(canvas, "pointerleave", e => {
            if (e.isPrimary && e.pointerType !== "touch") send("leave");
        });
        listen(canvas, "contextmenu", e => e.preventDefault());
        listen(canvas, "wheel", e => {
            e.preventDefault();
            position(e);
            const unit = e.deltaMode === 1 ? 56 : e.deltaMode === 2 ? canvas.clientHeight : 1;
            send("scroll", -e.deltaX * unit / this.scale, -e.deltaY * unit / this.scale);
        }, { passive: false });

        const access = (el, action, value = "") => {
            if (!el.dataset.id) return;
            host.access(el.dataset.id, action, value);
            wake();
        };
        listen(tree, "focusin", e => { if (!this.syncing) access(e.target, "focus"); });
        listen(tree, "click", e => access(e.target, "click"));
        listen(tree, "compositionstart", () => { this.composing = true; });
        listen(tree, "compositionupdate", e => send("preedit", 0, 0, e.data));
        listen(tree, "compositionend", e => {
            this.composing = false;
            send("preedit");
            if (e.data) send("text", 0, 0, e.data);
        });
        listen(tree, "beforeinput", e => {
            if (e.isComposing || this.composing || !e.cancelable) return;
            const keys = { deleteContentBackward: "Backspace", deleteContentForward: "Delete",
                insertLineBreak: "Enter", insertParagraph: "Enter" };
            if (e.inputType === "insertText" && e.data != null) send("text", 0, 0, e.data);
            else if (keys[e.inputType]) send("key", 0, 0, keys[e.inputType]);
            else return;
            e.preventDefault();
        });
        listen(tree, "input", e => {
            if (e.isComposing || this.composing || e.inputType === "insertCompositionText") return;
            const el = e.target;
            if (el.type === "password") {
                if (e.data) send("text", 0, 0, e.data);
            } else {
                access(el, el.dataset.role.endsWith("Input") ? "value" : "number", el.value);
            }
        });
        for (const target of [canvas, tree]) {
            listen(target, "focusin", () => send("focus", 1));
            listen(target, "focusout", e => {
                if (e.relatedTarget !== canvas && !tree.contains(e.relatedTarget)) send("focus", 0, 0, "", 0);
            });
            listen(target, "keydown", e => {
                if (this.composing || e.isComposing || e.keyCode === 229) return;
                const command = (e.ctrlKey || e.metaKey) && !e.getModifierState("AltGraph");
                const letter = [...e.key].length === 1;
                // Let the browser dispatch trusted copy/cut/paste events.
                if (command && ["c", "x", "v"].includes(e.key.toLowerCase())) return;
                send("key", 0, 0, e.key, modifiers(e));
                if (letter && !command) {
                    if (e.target.dataset.role?.endsWith("Input")) return;
                    send("text", 0, 0, e.key);
                }
                if (letter ? !command || "azy".includes(e.key.toLowerCase()) :
                    /^(Arrow|Backspace|Delete|Tab|Enter|Escape|Home|End|Page)/.test(e.key)) e.preventDefault();
            });
            listen(target, "keyup", e => send("modifiers", 0, 0, "", modifiers(e)));
            listen(target, "paste", e => {
                if (!e.clipboardData) return;
                e.preventDefault();
                send("paste", 0, 0, e.clipboardData.getData("text/plain"));
            });
            for (const type of ["copy", "cut"]) listen(target, type, e => {
                const el = e.target;
                if (!el.dataset.role?.endsWith("Input") || el.type === "password") return;
                const text = el.value.slice(el.selectionStart, el.selectionEnd);
                if (!text || !e.clipboardData) return;
                e.preventDefault();
                e.clipboardData.setData("text/plain", text);
                if (type === "cut") send("key", 0, 0, "Delete", 0);
            });
        }
        listen(window, "blur", () => { if (this.focused()) send("focus", 0, 0, "", 0); });
        listen(window, "focus", () => { if (this.focused()) send("focus", 1); });
        listen(canvas, "dragover", e => e.preventDefault());
        listen(canvas, "drop", async e => {
            e.preventDefault();
            for (const file of Array.from(e.dataTransfer.files)) {
                const bytes = new Uint8Array(await file.arrayBuffer());
                if (!this.host) return;
                host.file(file.name, bytes);
                wake();
            }
        });
    }

    focus(el) {
        this.syncing = true;
        el.focus({ preventScroll: true });
        this.syncing = false;
    }

    setVisible(visible) {
        this.canvas.style.visibility = visible ? "visible" : "hidden";
        this.tree.hidden = !visible;
    }

    focused() {
        return document.activeElement === this.canvas || this.tree.contains(document.activeElement);
    }

    alignTree(box) {
        Object.assign(this.tree.style, { left: box.left + "px", top: box.top + "px",
            width: box.width + "px", height: box.height + "px" });
    }

    sync(frame) {
        const { tree, controls, canvas, scale } = this;
        const focused = this.focused();
        if (frame.nodes) {
            const live = new Set();
            for (const n of frame.nodes) {
                if (live.has(n.id)) continue;
                live.add(n.id);
                let el = controls.get(n.id);
                if (el?.dataset.role !== n.role) {
                    el?.remove();
                    el = control(n);
                    controls.set(n.id, el);
                    tree.append(el);
                }
                el.bounds = n.rect;
                place(el, n.rect, scale);
                aria(el, "label", n.label || null);
                aria(el, "disabled", n.disabled || null);
                aria(el, "checked", n.toggled);
                aria(el, "expanded", n.expanded);
                aria(el, "selected", n.selected);
                if (n.role === "Label" && el.textContent !== n.label) el.textContent = n.label;
                if (n.numeric) {
                    const { min, max, value, step } = n.numeric;
                    aria(el, "valuenow", value);
                    aria(el, "valuemin", min);
                    aria(el, "valuemax", max);
                    if (el.tagName === "INPUT") {
                        el.min = min;
                        el.max = max;
                        el.step = step ?? "any";
                        el.value = value;
                    }
                }
                if (n.role.endsWith("Input") && !this.composing && el.value !== n.value) el.value = n.value ?? "";
            }
            for (const [id, el] of controls) {
                if (!live.has(id)) {
                    el.remove();
                    controls.delete(id);
                }
            }
        }
        const el = controls.get(frame.focus);
        if (focused && document.activeElement !== (el || canvas)) this.focus(el || canvas);
        if (frame.ime && frame.selection && el?.dataset.role.endsWith("Input") && !this.composing) {
            el.setSelectionRange(...frame.selection);
        }
    }

    wake() {
        this.dirty = true;
        this.schedule();
    }

    schedule() {
        if (this.host && !this.raf) this.raf = requestAnimationFrame(() => this.draw());
    }

    draw() {
        this.raf = 0;
        const { canvas, host } = this;
        const box = canvas.getBoundingClientRect();
        if (!box.width || !box.height) return;
        const ratio = Math.min(devicePixelRatio, this.limit / Math.max(box.width, box.height));
        const previousScale = this.scale;
        this.scale = Math.min(1, box.width / Math.max(this.minWidth, 1), box.height / Math.max(this.minHeight, 1));
        const width = Math.max(1, Math.round(box.width * ratio));
        const height = Math.max(1, Math.round(box.height * ratio));
        const dirty = this.dirty;
        this.dirty = false;
        const output = host.frame(width, height, ratio * this.scale, dirty);
        if (host.pending()) this.schedule();
        if (!output) return;
        const frame = JSON.parse(output);
        clearTimeout(this.timer);
        canvas.style.cursor = frame.cursor;
        this.alignTree(box);
        if (previousScale !== this.scale && !frame.nodes) {
            for (const el of this.controls.values()) place(el, el.bounds, this.scale);
        }
        this.sync(frame);
        for (const command of frame.commands) {
            if (command === "Close") return this.destroy();
            if (command === "Hide") this.setVisible(false);
            if (command === "Show") {
                this.setVisible(true);
                this.focus(canvas);
            }
            if (command.Copy != null) navigator.clipboard?.writeText(command.Copy).catch(console.warn);
            if (/^https?:\/\//.test(command.OpenUrl)) window.open(command.OpenUrl, "_blank", "noopener,noreferrer");
        }
        // Input can defer a press and release within one frame. Preserve the
        // touch position until the release has reached the widget.
        if (this.leaveAfterRelease) {
            if (--this.leaveAfterRelease === 0) host.input("leave", 0, 0, "", 255);
            this.wake();
        }
        if (frame.repaint) this.wake();
        else if (frame.delay != null) this.timer = setTimeout(() => this.wake(), Math.min(2147483647, frame.delay));
        if (!this.ready) {
            this.ready = true;
            canvas.dispatchEvent(new CustomEvent("rust-glass-ready", { detail: this }));
        }
    }

    destroy() {
        if (!this.host) return;
        this.abort.abort();
        this.observer.disconnect();
        cancelAnimationFrame(this.raf);
        clearTimeout(this.timer);
        this.tree.remove();
        this.controls.clear();
        const { canvas } = this;
        const [tabIndex, touch, cursor, visibility] = this.saved;
        if (tabIndex == null) canvas.removeAttribute("tabindex");
        else canvas.setAttribute("tabindex", tabIndex);
        Object.assign(canvas.style, { touchAction: touch, cursor, visibility });
        this.host.free();
        this.host = null;
        canvas.getContext("webgpu")?.unconfigure();
    }
}
