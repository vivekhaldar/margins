// DOM normalization, HTML sanitization, and block state helpers for Margins editor.
(() => {
  'use strict';
  const parts = (window.MarginsEditorParts = window.MarginsEditorParts || {});
  let doc, trackedDiff, getAnnotations, getPreviewState, getFolding, newBid, isChg, tops, chgs, byBid, insOf, delOf, drawParagraphRuns, tools;
  // ---------- html hygiene ----------
  const INLINE = new Set(['A', 'B', 'STRONG', 'I', 'EM', 'CODE', 'SPAN', 'U', 'S', 'SUB', 'SUP', 'MARK', 'SMALL', 'BR', 'IMG']);
  const KEEP_ATTRS = new Set(['href', 'src', 'alt', 'colspan', 'rowspan', 'start', 'data-task']);
  const SAFE_IMG = /^(margins-asset:|https?:|data:image\/(png|jpe?g|gif|webp|svg\+xml);)/i;

  const keepAttr = (el, name) => KEEP_ATTRS.has(name) || (name === 'data-app' && el.tagName === 'FIGURE') ||
    (el.tagName === 'INPUT' && ['type', 'checked'].includes(name));
  const apps = () => window.MarginsLiveApps;
  // Trusted documents keep live-app internals verbatim; everything else is sanitized.
  const keep = (x) => !!apps()?.keeps(x);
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
    t.content.querySelectorAll('script,style,iframe,object,embed,link,meta,svg,math,foreignObject').forEach((x) => { if (!keep(x)) x.remove(); });
    t.content.querySelectorAll('input:not([type=checkbox])').forEach(x => { if (!keep(x)) x.remove(); });
    t.content.querySelectorAll('*').forEach((x) => {
      if (keep(x)) return;
      [...x.attributes].forEach((a) => { if (!keepAttr(x, a.name) || /^\s*javascript:/i.test(a.value)) x.removeAttribute(a.name); });
    });
    t.content.querySelectorAll('img').forEach((x) => { if (!keep(x) && !SAFE_IMG.test(x.getAttribute('src') || '')) x.remove(); });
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

  // Copies hold each live app's canonical source, never its running DOM.
  const copyOf = (el) => apps()?.inertClone(el) || el.cloneNode(true);
  function clean(el) {
    const c = copyOf(el);
    window.MarginsTrackedDiff?.strip(c);
    c.querySelectorAll('.tools,.rb').forEach((x) => { if (!apps()?.insideApp(x)) x.remove(); });
    [c, ...c.querySelectorAll('*')].forEach((x) => {
      if (apps()?.insideApp(x)) return;
      [...x.attributes].forEach((a) => { if (!keepAttr(x, a.name)) x.removeAttribute(a.name); });
    });
    return c;
  }
  const squash = (s) => s.replace(/\s+/g, ' ').trim();
  function blockHTML(el) {
    if (isChg(el)) { const ins = insOf(el); return ins ? clean(ins).innerHTML.trim() : ''; }
    return clean(el).outerHTML.trim();
  }

  // Compare only the blocks an operation touches. Include both sides and the
  // identity of a pending change so accepting/rejecting it cannot go unnoticed.
  // Transient highlights, controls, and comments do not invalidate agent work.
  function blockState(el) {
    return JSON.stringify([blockHTML(el), isChg(el) ?
      [el.dataset.cid, el.dataset.step, el.dataset.kind, clean(delOf(el)).innerHTML.trim()] : null]);
  }
  function editConflict(options, blockIds, direct = false) {
    let conflict = false;
    if (options.blockStates && Object.keys(options.blockStates).length > 0 && !direct) {
      conflict = blockIds.some(id => {
        const el = byBid(id);
        return !el || !Object.hasOwn(options.blockStates, id) || options.blockStates[id] !== blockState(el);
      });
    } else {
      // Legacy callers and empty block snapshots require an unchanged document.
      conflict = options.expectedRevision != null && options.expectedRevision !== getAnnotations()?.state.revision;
    }
    return conflict ? {html: currentHTML(), annotations: getAnnotations()?.snapshot(), missing: [], changes: 0,
      conflict: true, error: 'revision-conflict'} : null;
  }

  function normalize() {
    syncChecklists();
    // Reparenting a live text node makes WebKit move the caret out to #doc.
    // Keep the actual endpoints so the next keystroke stays in this paragraph.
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
      } else if (n.nodeType === 1 && n.tagName === 'DIV' && !isChg(n) && !n.classList.contains('conflict-card')) {
        const p = document.createElement('p'); p.append(...n.childNodes); if (n.dataset.bid) p.dataset.bid = n.dataset.bid; n.replaceWith(p);
        points.forEach(point => { if (point.node === n) point.node = p; });
        moved = true;
      }
    });
    if (!doc.textContent.trim() && !doc.querySelector('img,hr,table,.chg,.conflict-card')) {
      doc.querySelectorAll(':scope > br').forEach(remove);
    }
    if (moved && points.length) selection.setBaseAndExtent(points[0].node, points[0].offset, points[1].node, points[1].offset);
    const seen = new Set();
    tops().forEach((el) => {
      if (el.tagName === 'BR' || el.classList.contains('conflict-card')) return;
      let b = el.dataset.bid;
      if (!b || seen.has(b)) { b = newBid(); el.dataset.bid = b; }
      seen.add(b);
    });
    chgs().forEach((ch) => {
      if (!ch.querySelector(':scope > .tools')) ch.appendChild(tools());
      const d = delOf(ch); if (d) d.contentEditable = 'false';
    });
    apps()?.mountAll();
    drawParagraphRuns();
    trackedDiff?.refresh();
    getFolding?.()?.refresh();
    doc.classList.toggle('empty', !doc.textContent.trim() && !doc.querySelector('img,hr,table'));
  }

  const chrome = (c, selector) => [...c.querySelectorAll(selector)].filter((x) => !apps()?.insideApp(x));
  function currentHTML() {
    if (getPreviewState()?.savedHTML() != null) return getPreviewState()?.savedHTML();
    const c = copyOf(doc);
    window.MarginsTrackedDiff?.strip(c);
    chrome(c, '.conflict-card').forEach((x) => x.remove());
    chrome(c, '.conflict-hidden').forEach((x) => {
      x.classList.remove('conflict-hidden');
      x.removeAttribute('data-conflict-id');
      if (!x.className) x.removeAttribute('class');
    });
    chrome(c, '.folded-heading,.folded-hidden').forEach((x) => {
      x.classList.remove('folded-heading', 'folded-hidden');
      x.removeAttribute('data-fold-label');
      if (!x.className) x.removeAttribute('class');
    });
    chrome(c, '.sel,.cur,.peek,.flash,.refining,.paragraph-working').forEach((x) => {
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

  parts.initDom = (ctx) => {
    ({doc, trackedDiff, getAnnotations, getPreviewState, getFolding, newBid, isChg, tops, chgs, byBid, insOf, delOf, drawParagraphRuns, tools} = ctx);
    apps()?.connect({blocksFrom, normalize});
    return {
      SAFE_IMG, keepAttr, sanitize, squash, syncChecklists, blocksFrom, clean,
      blockHTML, blockState, editConflict, normalize, currentHTML, sectionOf,
    };
  };
})();
