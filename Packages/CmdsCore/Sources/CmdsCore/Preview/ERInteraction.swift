import Foundation

/// The Markdown preview's own script for ER diagrams (#878, maps-detail.md 4.4): zoom, pan and fit; a click on an
/// entity shows its relationships and details; dragging a box (or arrow keys on it) moves it.
///
/// Pages still run no script of their own (`allowsContentJavaScript` stays off). The app adds this one as a user
/// script in its own content world, where the page cannot reach it or its message handler. It reads only the data
/// attributes `ERDrawing` writes, builds its controls with DOM calls (no HTML strings) and sends the app only
/// `{op: "move", er, name, x, y}`, `{op: "reset", er}` and `{op: "edit", er, first, count, hash, name}` (`name` empty: add a
/// table), which the app checks before doing anything; an edit opens the app's own sheet.
public enum ERInteraction {
    public static let handlerName = "cmdsER"
    public static let worldName = "cmds-preview"

    /// The script, with the controls' labels (already localized by the app) put in as a JSON object.
    public static func script(labels: [String: String]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: labels, options: [.sortedKeys])) ?? Data("{}".utf8)
        return source.replacingOccurrences(of: "__LABELS__", with: String(decoding: data, as: UTF8.self))
    }

    /// The label keys `script(labels:)` expects.
    public static let labelKeys = ["zoomOut", "zoomIn", "fit", "actual", "reset", "resetHelp", "hint", "close", "edit", "add"]

    static let source = #"""
    (() => {
      if (window.cmdsER) return;
      const L = __LABELS__;
      const post = (m) => { try { window.webkit.messageHandlers.cmdsER.postMessage(m); } catch (e) {} };
      const state = new Map();
      const figures = () => Array.from(document.querySelectorAll('figure.cmds-map.er[data-er]'));
      const editTable = (fig, name) => post({ op: 'edit', er: Number(fig.dataset.er), first: Number(fig.dataset.first),
        count: Number(fig.dataset.count), hash: fig.dataset.hash || '', name });
      const parts = (fig, i) => fig.querySelectorAll(`svg [data-a="${i}"], svg [data-b="${i}"]`);

      function setup(fig) {
        const svg = fig.querySelector(':scope > svg');
        if (!svg || fig.dataset.ready) return;
        fig.dataset.ready = '1';
        const box = svg.viewBox.baseVal;
        const W = box.width, H = box.height;
        const er = Number(fig.dataset.er);
        const bar = document.createElement('div');
        bar.className = 'er-bar';
        const view = document.createElement('div');
        view.className = 'er-view';
        view.tabIndex = -1;
        svg.replaceWith(view);
        view.appendChild(svg);
        fig.insertBefore(bar, view);
        const detail = document.createElement('div');
        detail.className = 'er-detail';
        detail.hidden = true;
        view.after(detail);
        const st = { scale: 1, focus: null, fig, view, svg, W, H };
        state.set(fig, st);

        const button = (text, title, fn) => {
          const b = document.createElement('button');
          b.type = 'button';
          b.textContent = text;
          if (title) { b.title = title; b.setAttribute('aria-label', title); }
          b.addEventListener('click', (e) => { e.preventDefault(); fn(); });
          bar.appendChild(b);
          return b;
        };
        button('−', L.zoomOut, () => zoom(st, st.scale / 1.25));
        const pct = document.createElement('span');
        pct.className = 'er-pct';
        bar.appendChild(pct);
        st.pct = pct;
        button('+', L.zoomIn, () => zoom(st, st.scale * 1.25));
        button(L.fit, null, () => fit(st));
        button(L.actual, null, () => zoom(st, 1));
        if (fig.dataset.first) button(L.add, null, () => editTable(fig, ''));
        if (fig.hasAttribute('data-arranged')) button(L.reset, L.resetHelp, () => post({ op: 'reset', er }));
        const hint = document.createElement('span');
        hint.className = 'er-hint';
        hint.textContent = L.hint;
        bar.appendChild(hint);
        zoom(st, 1);

        // Panning: drag the background; zoom: ⌘ or Ctrl with the scroll wheel, around the pointer.
        let pan = null;
        view.addEventListener('mousedown', (e) => {
          if (e.button !== 0 || e.target.closest('[data-e]')) return;
          pan = { x: e.clientX, y: e.clientY, left: view.scrollLeft, top: view.scrollTop, moved: false };
          e.preventDefault();
        });
        window.addEventListener('mousemove', (e) => {
          if (!pan) return;
          const dx = e.clientX - pan.x, dy = e.clientY - pan.y;
          if (Math.abs(dx) + Math.abs(dy) > 3) { pan.moved = true; view.classList.add('panning'); }
          view.scrollLeft = pan.left - dx;
          view.scrollTop = pan.top - dy;
        });
        window.addEventListener('mouseup', () => {
          if (!pan) return;
          if (!pan.moved) unfocus(st);
          pan = null;
          view.classList.remove('panning');
        });
        view.addEventListener('wheel', (e) => {
          if (!(e.metaKey || e.ctrlKey)) return;
          e.preventDefault();
          const r = view.getBoundingClientRect();
          zoom(st, st.scale * Math.exp(-e.deltaY / 300), e.clientX - r.left, e.clientY - r.top);
        }, { passive: false });
        fig.addEventListener('keydown', (e) => {
          if (e.key === 'Escape' && st.focus !== null) { unfocus(st); e.preventDefault(); }
        });

        for (const g of svg.querySelectorAll('g.entity[data-e]')) {
          const i = Number(g.dataset.e);
          g.setAttribute('tabindex', '0');
          g.setAttribute('role', 'button');
          g.setAttribute('aria-pressed', 'false');
          g.setAttribute('aria-label', g.dataset.name || '');
          let drag = null;
          g.addEventListener('mousedown', (e) => {
            if (e.button !== 0) return;
            const rect = g.querySelector('rect');
            drag = { x: e.clientX, y: e.clientY, bx: Number(rect.getAttribute('x')), by: Number(rect.getAttribute('y')), moved: false };
            e.preventDefault();
            e.stopPropagation();
            g.focus({ preventScroll: true });
          });
          window.addEventListener('mousemove', (e) => {
            if (!drag) return;
            const dx = (e.clientX - drag.x) / st.scale, dy = (e.clientY - drag.y) / st.scale;
            if (!drag.moved && Math.abs(dx) + Math.abs(dy) < 3 / st.scale) return;
            if (!drag.moved) { drag.moved = true; fig.classList.add('dragging'); parts(fig, i).forEach((p) => p.classList.add('moving')); }
            drag.dx = dx; drag.dy = dy;
            g.setAttribute('transform', `translate(${dx} ${dy})`);
          });
          window.addEventListener('mouseup', () => {
            if (!drag) return;
            const d = drag;
            drag = null;
            if (!d.moved) { toggle(st, i); return; }
            move(st, g, d.bx + d.dx, d.by + d.dy);
          });
          g.addEventListener('keydown', (e) => {
            if (e.key === 'Enter' || e.key === ' ') { toggle(st, i); e.preventDefault(); return; }
            const step = e.shiftKey ? 50 : 10;
            const delta = { ArrowLeft: [-step, 0], ArrowRight: [step, 0], ArrowUp: [0, -step], ArrowDown: [0, step] }[e.key];
            if (!delta || !e.altKey) return;
            e.preventDefault();
            const rect = g.querySelector('rect');
            move(st, g, Number(rect.getAttribute('x')) + delta[0], Number(rect.getAttribute('y')) + delta[1]);
          });
        }
      }

      function move(st, g, x, y) {
        const clamp = (v) => Math.min(20000, Math.max(0, Math.round(v)));
        post({ op: 'move', er: Number(st.fig.dataset.er), name: g.dataset.name || '', x: clamp(x), y: clamp(y) });
      }

      function zoom(st, scale, px, py) {
        const s = Math.min(4, Math.max(0.1, scale));
        const r = st.view.getBoundingClientRect();
        const cx = px ?? r.width / 2, cy = py ?? r.height / 2;
        const ox = (st.view.scrollLeft + cx) / st.scale, oy = (st.view.scrollTop + cy) / st.scale;
        st.scale = s;
        st.svg.setAttribute('width', String(st.W * s));
        st.svg.setAttribute('height', String(st.H * s));
        st.view.scrollLeft = ox * s - cx;
        st.view.scrollTop = oy * s - cy;
        st.pct.textContent = `${Math.round(s * 100)}%`;
      }

      function fit(st) {
        const width = st.view.clientWidth || st.W;
        const height = Math.max(160, window.innerHeight * 0.75);
        zoom(st, Math.min(4, (width - 2) / st.W, (height - 2) / st.H));
        st.view.scrollLeft = 0;
        st.view.scrollTop = 0;
      }

      function toggle(st, i) {
        if (st.focus === i) unfocus(st); else focus(st, i);
      }

      function unfocus(st) {
        st.focus = null;
        st.fig.classList.remove('focused');
        st.fig.querySelectorAll('svg .on').forEach((n) => n.classList.remove('on', 'chosen'));
        st.fig.querySelectorAll('svg g.entity[aria-pressed="true"]').forEach((n) => n.setAttribute('aria-pressed', 'false'));
        st.fig.querySelector('.er-detail').hidden = true;
      }

      function focus(st, i) {
        unfocus(st);
        const fig = st.fig;
        const self = fig.querySelector(`svg g.entity[data-e="${i}"]`);
        if (!self) return;
        st.focus = i;
        fig.classList.add('focused');
        self.classList.add('on', 'chosen');
        self.setAttribute('aria-pressed', 'true');
        parts(fig, i).forEach((p) => {
          p.classList.add('on');
          for (const end of [p.dataset.a, p.dataset.b]) fig.querySelector(`svg g.entity[data-e="${end}"]`)?.classList.add('on');
        });
        const detail = fig.querySelector('.er-detail');
        detail.replaceChildren();
        const close = document.createElement('button');
        close.type = 'button';
        close.className = 'er-close';
        close.textContent = '×';
        close.title = L.close;
        close.setAttribute('aria-label', L.close);
        close.addEventListener('click', () => unfocus(st));
        detail.appendChild(close);
        if (fig.dataset.first) {
          const edit = document.createElement('button');
          edit.type = 'button';
          edit.className = 'er-edit';
          edit.textContent = L.edit;
          edit.addEventListener('click', () => editTable(fig, self.dataset.name || ''));
          detail.appendChild(edit);
        }
        const table = fig.querySelector(`.cmds-map-text table[data-e="${i}"]`);
        if (table) detail.appendChild(table.cloneNode(true));
        const items = fig.querySelectorAll(`.cmds-map-text li[data-a="${i}"], .cmds-map-text li[data-b="${i}"]`);
        if (items.length) {
          const list = document.createElement('ul');
          items.forEach((li) => list.appendChild(li.cloneNode(true)));
          detail.appendChild(list);
        }
        detail.hidden = false;
      }

      window.cmdsER = {
        // By diagram ordinal and table id, so a reload after an outside edit never lands on another table.
        state: () => figures().map((fig) => {
          const st = state.get(fig);
          if (!st) return null;
          const name = (i) => (i === null ? null : fig.querySelector(`svg g.entity[data-e="${i}"]`)?.dataset.name ?? null);
          const active = document.activeElement;
          const keyboard = active && fig.contains(active) && active.matches('g.entity') ? active.dataset.name : null;
          return { er: fig.dataset.er, scale: st.scale, left: st.view.scrollLeft, top: st.view.scrollTop, focus: name(st.focus), keyboard };
        }),
        restore: (list) => {
          if (!Array.isArray(list)) return;
          for (const fig of figures()) {
            const st = state.get(fig), saved = list.find((s) => s && s.er === fig.dataset.er);
            if (!st || !saved || typeof saved.scale !== 'number') continue;
            zoom(st, saved.scale);
            st.view.scrollLeft = Number(saved.left) || 0;
            st.view.scrollTop = Number(saved.top) || 0;
            const byName = (n) => [...fig.querySelectorAll('svg g.entity[data-e]')].find((g) => g.dataset.name === n);
            const focused = typeof saved.focus === 'string' ? byName(saved.focus) : null;
            if (focused) focus(st, Number(focused.dataset.e));
            const keyboard = typeof saved.keyboard === 'string' ? byName(saved.keyboard) : null;
            if (keyboard) keyboard.focus({ preventScroll: true });
          }
        },
      };
      figures().forEach(setup);
    })();
    """#
}
