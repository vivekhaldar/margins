// Section folding for headings (H1-H3) in the Margins editor.
(() => {
  'use strict';

  const CHEVRON_DOWN = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M2.5 4.25L6 7.75L9.5 4.25"/></svg>';
  const CHEVRON_RIGHT = '<svg viewBox="0 0 12 12" aria-hidden="true"><path d="M4.25 2.5L7.75 6L4.25 9.5"/></svg>';

  function headingLevel(el, maxLevel = 3) {
    if (!el || el.nodeType !== 1) return 0;
    const re = maxLevel === 3 ? /^H[1-3]$/ : /^H[1-6]$/;
    if (re.test(el.tagName)) return +el.tagName[1];
    if (el.classList.contains('chg')) {
      const ins = el.querySelector(':scope > ins');
      const first = ins && ins.firstElementChild;
      if (first && re.test(first.tagName) && ins.children.length === 1) {
        return +first.tagName[1];
      }
    }
    return 0;
  }

  function editableHeadingEl(el) {
    if (!el) return null;
    if (el.classList.contains('chg')) {
      const ins = el.querySelector(':scope > ins');
      return (ins && ins.firstElementChild) || ins || el;
    }
    return el;
  }

  function findNextHeading(blocks, currentIndex, delta) {
    const visible = [];
    for (let i = 0; i < blocks.length; i++) {
      if (blocks[i].navLevel > 0 && !blocks[i].hidden) visible.push(i);
    }
    if (!visible.length) return null;
    if (delta > 0) {
      const idx = visible.find((i) => i > currentIndex);
      return idx !== undefined ? blocks[idx] : null;
    }
    if (currentIndex < 0) return blocks[visible[visible.length - 1]];
    for (let k = visible.length - 1; k >= 0; k--) {
      if (visible[k] < currentIndex) return blocks[visible[k]];
    }
    return null;
  }

  function findFoldTarget(state, blockId, action) {
    const idx = state.findIndex((item) => item.id === blockId);
    if (idx < 0) return null;
    const cur = state[idx];
    if (action === 'unfold') {
      if (cur.folded) return cur.id;
      if (!cur.hidden) return null;
      let bound = cur.level > 0 ? cur.level : Infinity;
      for (let i = idx - 1; i >= 0; i--) {
        const item = state[i];
        if (item.level > 0 && item.level < bound) {
          bound = item.level;
          if (item.folded) return item.id;
        }
      }
      return null;
    }
    if (action === 'toggle' && cur.level > 0 && cur.foldable) return cur.id;
    if (action === 'fold' && cur.level > 0 && cur.foldable && !cur.folded) return cur.id;
    let bound = cur.level > 0 ? cur.level : Infinity;
    for (let i = idx - 1; i >= 0; i--) {
      const item = state[i];
      if (item.level > 0 && item.level < bound) {
        bound = item.level;
        if (item.foldable && (action === 'toggle' || !item.folded)) return item.id;
      }
    }
    return null;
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
      btn.title = item.folded ? `Unfold section (${item.childCount} hidden) (⌃⌘→)` : 'Fold section (⌃⌘←)';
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

  function navigateHeadingInDoc(doc, scroller, tops, flash, delta) {
    const navBlocks = tops().filter((el) => el.dataset.bid).map((el) => ({
      id: el.dataset.bid,
      navLevel: headingLevel(el, 6),
      hidden: el.classList.contains('folded-hidden'),
      el,
    }));
    const sel = typeof getSelection === 'function' ? getSelection() : null;
    let curIdx = -1;
    if (sel?.rangeCount && doc.contains(sel.anchorNode)) {
      const curBlock = topLevelOf(doc, sel.anchorNode);
      curIdx = navBlocks.findIndex((b) => b.el === curBlock);
    } else {
      const edge = scroller.getBoundingClientRect().top + 80;
      navBlocks.forEach((b, i) => {
        if (b.navLevel > 0 && !b.hidden && b.el.getBoundingClientRect().top <= edge) curIdx = i;
      });
    }
    const target = findNextHeading(navBlocks, curIdx, delta >= 0 ? 1 : -1);
    if (!target) return null;
    if (!doc.classList.contains('ro')) {
      const headingEl = editableHeadingEl(target.el);
      doc.focus?.({ preventScroll: true });
      if (sel && headingEl) sel.collapse(headingEl, 0);
    }
    const top = target.el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop - 24;
    scroller.scrollTo({ top: Math.max(0, top), behavior: 'smooth' });
    flash?.(target.el);
    return target.id;
  }

  function revealHiddenNode(doc, lastState, foldedIds, node) {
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
    return changed;
  }

  function bindFoldClicks(doc, getState, onToggle) {
    doc.addEventListener('click', (e) => {
      const block = topLevelOf(doc, e.target);
      const item = block?.dataset?.bid ? getState().find((x) => x.id === block.dataset.bid) : null;
      const sel = typeof getSelection === 'function' ? getSelection() : null;
      if (!item || !item.foldable || (sel && !sel.isCollapsed)) return;
      if (doc.classList.contains('ro') || e.altKey || clickedFoldBadge(block, e)) { e.preventDefault(); onToggle(item.id); }
    });
  }

  function create({ doc, scroller, foldmarks, tops, flash, onLayoutChange }) {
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

    function setFolded(bid, shouldFold) {
      if (!bid || document.body.classList.contains('semantic-zoom') || shouldFold === foldedIds.has(bid)) return false;
      if (shouldFold) foldedIds.add(bid); else foldedIds.delete(bid);
      refresh(false);
      if (shouldFold) {
        collapseCaretFromHidden(doc, lastState);
        lastState.find((x) => x.id === bid)?.el?.scrollIntoView?.({ block: 'nearest', behavior: 'smooth' });
      }
      onLayoutChange?.();
      return true;
    }

    function toggle(bid) { if (!bid) return false; setFolded(bid, !foldedIds.has(bid)); return foldedIds.has(bid); }
    function reveal(node) {
      if (!revealHiddenNode(doc, lastState, foldedIds, node)) return false;
      refresh(false); onLayoutChange?.(); return true;
    }
    function foldAction(action) {
      if (document.body.classList.contains('semantic-zoom')) return false;
      const sel = typeof getSelection === 'function' ? getSelection() : null;
      const bid = sel?.rangeCount && doc.contains(sel.anchorNode) ? topLevelOf(doc, sel.anchorNode)?.dataset?.bid : null;
      const targetId = bid ? findFoldTarget(lastState, bid, action) : null;
      if (!targetId) return false;
      return action === 'toggle' ? toggle(targetId) : setFolded(targetId, action === 'fold');
    }
    function foldAll() {
      if (document.body.classList.contains('semantic-zoom')) return;
      lastState.forEach((item) => { if (item.foldable) foldedIds.add(item.id); });
      refresh(false); collapseCaretFromHidden(doc, lastState); onLayoutChange?.();
    }
    function unfoldAll() {
      if (document.body.classList.contains('semantic-zoom') || !foldedIds.size) return;
      foldedIds.clear(); refresh(); onLayoutChange?.();
    }
    function reset() { foldedIds.clear(); lastState = []; if (foldmarks) foldmarks.replaceChildren(); }

    bindFoldClicks(doc, () => lastState, toggle);
    if (typeof ResizeObserver !== 'undefined') new ResizeObserver(scheduleMarks).observe(doc);
    window.addEventListener('resize', scheduleMarks);

    const navigateHeading = (delta) => navigateHeadingInDoc(doc, scroller, tops, flash, delta);
    const foldCurrent = () => foldAction('fold'), unfoldCurrent = () => foldAction('unfold'), toggleFoldCurrent = () => foldAction('toggle');
    return {
      refresh, drawMarks, scheduleMarks, toggle, reveal, foldAll, unfoldAll, reset,
      navigateHeading, foldCurrent, unfoldCurrent, toggleFoldCurrent,
      isFolded: (bid) => foldedIds.has(bid),
      api: {
        toggleFold: toggle, foldAll, unfoldAll, isFolded: (bid) => foldedIds.has(bid),
        navigateHeading, foldCurrent, unfoldCurrent, toggleFoldCurrent,
      },
    };
  }

  (typeof window !== 'undefined' ? window : globalThis).MarginsFolding = {
    headingLevel, computeFoldState, findNextHeading, findFoldTarget, create,
  };
})();
