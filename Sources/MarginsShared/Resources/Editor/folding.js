// Section folding for headings (H1-H3) in the Margins editor.
(() => {
  'use strict';

  const CHEVRON_DOWN = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M2.5 4.25L6 7.75L9.5 4.25"/></svg>';
  const CHEVRON_RIGHT = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M4.25 2.5L7.75 6L4.25 9.5"/></svg>';

  function headingLevel(el) {
    if (!el || el.nodeType !== 1) return 0;
    if (/^H[1-3]$/.test(el.tagName)) return +el.tagName[1];
    if (el.classList.contains('chg')) {
      const ins = el.querySelector(':scope > ins');
      const first = ins && ins.firstElementChild;
      if (first && /^H[1-3]$/.test(first.tagName) && ins.children.length === 1) {
        return +first.tagName[1];
      }
    }
    return 0;
  }

  function computeFoldState(blocks, foldedIds) {
    const result = blocks.map((b) => ({
      id: b.id,
      level: b.level || 0,
      el: b.el,
      childCount: 0,
      foldable: false,
      folded: false,
      hidden: false,
    }));

    for (let i = 0; i < result.length; i++) {
      const level = result[i].level;
      if (level <= 0) continue;
      let count = 0;
      for (let j = i + 1; j < result.length; j++) {
        if (result[j].level > 0 && result[j].level <= level) break;
        count++;
      }
      result[i].childCount = count;
      result[i].foldable = count > 0;
      result[i].folded = count > 0 && Boolean(foldedIds && foldedIds.has(result[i].id));
    }

    let hideUntilLevel = Infinity;
    for (const item of result) {
      if (item.level > 0 && item.level <= hideUntilLevel) hideUntilLevel = Infinity;
      item.hidden = hideUntilLevel < Infinity;
      if (!item.hidden && item.folded) hideUntilLevel = item.level;
    }
    return result;
  }

  function topLevelOf(doc, node) {
    let cur = node && (node.nodeType === 1 ? node : node.parentElement);
    while (cur && cur.parentElement && cur.parentElement !== doc) cur = cur.parentElement;
    return cur && cur.parentElement === doc ? cur : null;
  }

  function applyFoldClasses(state, foldedIds) {
    const activeFolded = new Set();
    for (const item of state) {
      const el = item.el;
      if (!el) continue;
      el.classList.toggle('folded-hidden', item.hidden);
      el.classList.toggle('folded-heading', item.folded);
      if (item.folded) {
        activeFolded.add(item.id);
        el.dataset.foldLabel = `${item.childCount} hidden`;
      } else {
        delete el.dataset.foldLabel;
      }
    }
    for (const id of [...foldedIds]) {
      if (!activeFolded.has(id)) foldedIds.delete(id);
    }
  }

  function renderFoldMarks(doc, scroller, foldmarks, state, onToggle) {
    if (!foldmarks) return;
    foldmarks.replaceChildren();
    if (document.body.classList.contains('semantic-zoom')) return;
    const sr = scroller.getBoundingClientRect();
    const ar = doc.getBoundingClientRect();
    const padLeft = parseFloat(getComputedStyle(doc).paddingLeft) || 64;
    const left = ar.left - sr.left + scroller.scrollLeft + Math.max(6, padLeft - 26);

    for (const item of state) {
      if (item.hidden || !item.foldable || !item.el) continue;
      const r = item.el.getBoundingClientRect();
      if (!r.height) continue;
      const lineH = parseFloat(getComputedStyle(item.el).lineHeight) || Math.min(28, r.height);
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'foldmark' + (item.folded ? ' folded' : '');
      btn.dataset.bid = item.id;
      btn.setAttribute('aria-expanded', item.folded ? 'false' : 'true');
      btn.title = item.folded ? `Unfold section (${item.childCount} hidden)` : 'Fold section';
      btn.innerHTML = item.folded ? CHEVRON_RIGHT : CHEVRON_DOWN;
      btn.style.top = (r.top - sr.top + scroller.scrollTop + Math.max(0, (Math.min(lineH, r.height) - 20) / 2)) + 'px';
      btn.style.left = left + 'px';
      btn.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation(); });
      btn.addEventListener('click', (e) => { e.preventDefault(); e.stopPropagation(); onToggle(item.id); });
      foldmarks.appendChild(btn);
    }
  }

  function clickedFoldBadge(headingEl, e) {
    if (!headingEl.classList.contains('folded-heading')) return false;
    const range = document.createRange();
    range.selectNodeContents(headingEl);
    const rects = range.getClientRects();
    const last = rects.length ? rects[rects.length - 1] : headingEl.getBoundingClientRect();
    return e.clientX > last.right + 4;
  }

  function collapseCaretFromHidden(doc, lastState) {
    const sel = typeof getSelection === 'function' ? getSelection() : null;
    const anchorBlock = sel?.rangeCount && doc.contains(sel.anchorNode) ? topLevelOf(doc, sel.anchorNode) : null;
    if (!anchorBlock?.classList.contains('folded-hidden')) return;
    const idx = lastState.findIndex((item) => item.el === anchorBlock);
    for (let i = idx - 1; i >= 0; i--) {
      if (!lastState[i].hidden && lastState[i].el) { sel.collapse(lastState[i].el, 0); break; }
    }
  }

  function create({ doc, scroller, foldmarks, tops, byBid, onLayoutChange }) {
    const foldedIds = new Set();
    let lastState = [];
    let drawTimer = null;

    const drawMarks = () => renderFoldMarks(doc, scroller, foldmarks, lastState, toggle);
    const scheduleMarks = () => { clearTimeout(drawTimer); drawTimer = setTimeout(drawMarks, 40); };

    function refresh(revealSelection = true) {
      const blocks = tops().filter((el) => el.dataset.bid).map((el) => ({
        id: el.dataset.bid, level: headingLevel(el), el,
      }));
      lastState = computeFoldState(blocks, foldedIds);
      applyFoldClasses(lastState, foldedIds);
      if (revealSelection) {
        const sel = typeof getSelection === 'function' ? getSelection() : null;
        if (sel?.rangeCount && doc.contains(sel.anchorNode) && reveal(sel.anchorNode)) return;
      }
      drawMarks();
    }

    function toggle(bid) {
      if (!bid) return false;
      if (foldedIds.has(bid)) foldedIds.delete(bid);
      else foldedIds.add(bid);
      refresh(false);
      if (foldedIds.has(bid)) collapseCaretFromHidden(doc, lastState);
      onLayoutChange?.();
      return foldedIds.has(bid);
    }

    function reveal(node) {
      const target = topLevelOf(doc, node);
      if (!target || !target.classList.contains('folded-hidden')) return false;
      const idx = lastState.findIndex((item) => item.el === target);
      if (idx < 0) return false;
      let changed = false, minLevel = lastState[idx].level > 0 ? lastState[idx].level : Infinity;
      for (let i = idx - 1; i >= 0; i--) {
        const item = lastState[i];
        if (item.level > 0 && item.level < minLevel) {
          minLevel = item.level;
          if (foldedIds.delete(item.id)) changed = true;
        }
      }
      if (changed) { refresh(false); onLayoutChange?.(); }
      return changed;
    }

    function foldAll() {
      lastState.forEach((item) => { if (item.foldable) foldedIds.add(item.id); });
      refresh(false);
      collapseCaretFromHidden(doc, lastState);
      onLayoutChange?.();
    }
    function unfoldAll() { if (!foldedIds.size) return; foldedIds.clear(); refresh(); onLayoutChange?.(); }
    function reset() { foldedIds.clear(); lastState = []; if (foldmarks) foldmarks.replaceChildren(); }

    doc.addEventListener('click', (e) => {
      const block = topLevelOf(doc, e.target);
      if (!block || !block.dataset.bid) return;
      const item = lastState.find((x) => x.id === block.dataset.bid);
      if (!item || !item.foldable) return;
      const sel = typeof getSelection === 'function' ? getSelection() : null;
      if (sel && !sel.isCollapsed) return;
      if (doc.classList.contains('ro') || e.altKey || clickedFoldBadge(block, e)) { e.preventDefault(); toggle(item.id); }
    });
    if (typeof ResizeObserver !== 'undefined') new ResizeObserver(scheduleMarks).observe(doc);
    window.addEventListener('resize', scheduleMarks);

    return {
      refresh, drawMarks, scheduleMarks, toggle, reveal, foldAll, unfoldAll, reset,
      isFolded: (bid) => foldedIds.has(bid),
      api: { toggleFold: toggle, foldAll, unfoldAll, isFolded: (bid) => foldedIds.has(bid) },
    };
  }

  (typeof window !== 'undefined' ? window : globalThis).MarginsFolding = { headingLevel, computeFoldState, create };
})();
