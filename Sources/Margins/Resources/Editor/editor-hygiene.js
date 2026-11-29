// Block IDs, HTML sanitization, checklist sync, and DOM normalization for the Margins editor.
(() => {
  'use strict';
  const INLINE = new Set(['A', 'B', 'STRONG', 'I', 'EM', 'CODE', 'SPAN', 'U', 'S', 'SUB', 'SUP', 'MARK', 'SMALL', 'BR', 'IMG']);
  const KEEP_ATTRS = new Set(['href', 'src', 'alt', 'colspan', 'rowspan', 'start', 'data-task']);
  const SAFE_IMG = /^(margins-asset:|https?:|data:image\/(png|jpe?g|gif|webp|svg\+xml);)/i;
  const keepAttr = (el, name) => KEEP_ATTRS.has(name) ||
    (el.tagName === 'INPUT' && ['type', 'checked'].includes(name));

  function create({ doc, trackedDiff, getAnnotations, tools, drawParagraphRuns }) {
    let bseq = 0, cseq = 0;
    const newBid = () => 'b' + (++bseq);
    const newCid = () => 'c' + (++cseq);
    function bumpSeq() {
      doc.querySelectorAll('[data-bid]').forEach((e) => { const m = /^b(\d+)$/.exec(e.dataset.bid); if (m) bseq = Math.max(bseq, +m[1]); });
      doc.querySelectorAll('[data-cid]').forEach((e) => { const m = /^c(\d+)$/.exec(e.dataset.cid); if (m) cseq = Math.max(cseq, +m[1]); });
    }

    const isChg = (el) => el && el.nodeType === 1 && el.classList.contains('chg');
    const tops = () => [...doc.children];
    const chgs = () => [...doc.querySelectorAll(':scope > .chg')];
    const byBid = (id) => tops().find((e) => e.dataset.bid === id);
    const byCid = (id) => chgs().find((e) => e.dataset.cid === id);
    const insOf = (ch) => ch.querySelector(':scope > ins');
    const delOf = (ch) => ch.querySelector(':scope > del');

    function syncChecklists() {
      doc.querySelectorAll('ul[data-task] > li').forEach(li => {
        if (!li.querySelector(':scope > input[type=checkbox]')) {
          const box = document.createElement('input'); box.type = 'checkbox'; li.prepend(box);
        }
      });
      doc.querySelectorAll('input[type=checkbox]').forEach(box => {
        box.contentEditable = 'false';
        box.setAttribute('aria-label', 'Task complete');
      });
    }

    function blocksFrom(html) {
      const t = document.createElement('template');
      t.innerHTML = html || '';
      // Diagrams reach the editor as <img src="margins-asset://…">; Swift lifts inline <svg> out first.
      t.content.querySelectorAll('script,style,iframe,object,embed,link,meta,svg,math,foreignObject').forEach((x) => x.remove());
      t.content.querySelectorAll('input:not([type=checkbox])').forEach(x => x.remove());
      t.content.querySelectorAll('*').forEach((x) => {
        [...x.attributes].forEach((a) => { if (!keepAttr(x, a.name) || /^\s*javascript:/i.test(a.value)) x.removeAttribute(a.name); });
      });
      t.content.querySelectorAll('img').forEach((x) => { if (!SAFE_IMG.test(x.getAttribute('src') || '')) x.remove(); });
      const out = [];
      let para = null;
      [...t.content.childNodes].forEach((n) => {
        if (n.nodeType === 3 && !n.textContent.trim()) return;
        if (n.nodeType === 8) return;
        if (n.nodeType === 3 || INLINE.has(n.tagName)) {
          if (!para) { para = document.createElement('p'); out.push(para); }
          para.appendChild(n);
        } else { para = null; out.push(n); }
      });
      return out;
    }
    const sanitize = (html) => { const d = document.createElement('div'); d.append(...blocksFrom(html)); return d.innerHTML; };

    function clean(el) {
      const c = el.cloneNode(true);
      window.MarginsTrackedDiff?.strip(c);
      c.querySelectorAll('.tools,.rb').forEach((x) => x.remove());
      [c, ...c.querySelectorAll('*')].forEach((x) => [...x.attributes].forEach((a) => { if (!keepAttr(x, a.name)) x.removeAttribute(a.name); }));
      return c;
    }
    const squash = (s) => s.replace(/\s+/g, ' ').trim();
    function blockHTML(el) {
      if (isChg(el)) { const ins = insOf(el); return ins ? clean(ins).innerHTML.trim() : ''; }
      return clean(el).outerHTML.trim();
    }

    function blockState(el) {
      return JSON.stringify([blockHTML(el), isChg(el) ?
        [el.dataset.cid, el.dataset.step, el.dataset.kind, clean(delOf(el)).innerHTML.trim()] : null]);
    }
    function editConflict(options, blockIds, direct = false) {
      const annotations = getAnnotations();
      let conflict = false;
      if (options.blockStates && Object.keys(options.blockStates).length > 0 && !direct) {
        conflict = blockIds.some(id => {
          const el = byBid(id);
          return !el || !Object.hasOwn(options.blockStates, id) || options.blockStates[id] !== blockState(el);
        });
      } else {
        conflict = options.expectedRevision != null && options.expectedRevision !== annotations?.state.revision;
      }
      return conflict ? {html: currentHTML(), annotations: annotations?.snapshot(), missing: [], changes: 0,
        conflict: true, error: 'revision-conflict'} : null;
    }

    function normalize() {
      syncChecklists();
      // Reparenting a live text node makes WebKit move the caret out to #doc.
      const selection = getSelection();
      const points = selection?.rangeCount && doc.contains(selection.anchorNode) && doc.contains(selection.focusNode)
        ? [{node: selection.anchorNode, offset: selection.anchorOffset}, {node: selection.focusNode, offset: selection.focusOffset}] : [];
      let moved = false;
      const remove = node => {
        const index = [...doc.childNodes].indexOf(node);
        points.forEach(point => {
          if (point.node === node) { point.node = doc; point.offset = index; }
          else if (point.node === doc && point.offset > index) point.offset--;
        });
        node.remove(); moved = true;
      };
      [...doc.childNodes].forEach((n) => {
        if (n.nodeType === 8) { remove(n); return; }
        if (n.nodeType === 3 && !n.textContent.trim() && !points.some(point => point.node === n)) { remove(n); return; }
        if (n.nodeType === 3 || (n.nodeType === 1 && INLINE.has(n.tagName) && n.tagName !== 'BR')) {
          const index = [...doc.childNodes].indexOf(n);
          const p = document.createElement('p'); doc.insertBefore(p, n); p.appendChild(n);
          points.forEach(point => {
            if (point.node === doc && (point.offset === index || point.offset === index + 1)) {
              point.node = p; point.offset -= index;
            }
          });
          moved = true;
        } else if (n.nodeType === 1 && n.tagName === 'DIV' && !isChg(n)) {
          const p = document.createElement('p'); p.append(...n.childNodes); if (n.dataset.bid) p.dataset.bid = n.dataset.bid; n.replaceWith(p);
          points.forEach(point => { if (point.node === n) point.node = p; });
          moved = true;
        }
      });
      if (!doc.textContent.trim() && !doc.querySelector('img,hr,table,.chg')) {
        doc.querySelectorAll(':scope > br').forEach(remove);
      }
      if (moved && points.length) selection.setBaseAndExtent(points[0].node, points[0].offset, points[1].node, points[1].offset);
      const seen = new Set();
      tops().forEach((el) => {
        if (el.tagName === 'BR') return;
        let b = el.dataset.bid;
        if (!b || seen.has(b)) { b = newBid(); el.dataset.bid = b; }
        seen.add(b);
      });
      chgs().forEach((ch) => {
        if (!ch.querySelector(':scope > .tools')) ch.appendChild(tools());
        const d = delOf(ch); if (d) d.contentEditable = 'false';
      });
      drawParagraphRuns();
      trackedDiff?.refresh();
      doc.classList.toggle('empty', !doc.textContent.trim() && !doc.querySelector('img,hr,table'));
    }

    function currentHTML() {
      const c = doc.cloneNode(true);
      window.MarginsTrackedDiff?.strip(c);
      c.querySelectorAll('.sel,.cur,.peek,.flash,.refining,.paragraph-working').forEach((x) => {
        x.classList.remove('sel', 'cur', 'peek', 'flash', 'refining', 'paragraph-working');
        if (!x.className) x.removeAttribute('class');
      });
      return c.innerHTML;
    }

    function sectionOf(node) {
      if (node && node.nodeType === 3) node = node.parentNode;
      if (!node || !doc.contains(node) || node === doc) return 'Document';
      let el = node;
      while (el.parentNode !== doc) el = el.parentNode;
      for (let cur = el; cur; cur = cur.previousElementSibling) {
        const h = /^H[12]$/.test(cur.tagName) ? cur : (isChg(cur) ? (insOf(cur) || cur).querySelector('h1,h2') : null);
        if (h && clean(h).textContent.trim()) return clean(h).textContent.trim();
      }
      return 'Document';
    }

    return {
      SAFE_IMG, keepAttr, newBid, newCid, bumpSeq, isChg, tops, chgs, byBid, byCid, insOf, delOf,
      syncChecklists, blocksFrom, sanitize, clean, squash, blockHTML, blockState, editConflict,
      normalize, currentHTML, sectionOf,
    };
  }

  window.MarginsEditorHygiene = { create };
})();
