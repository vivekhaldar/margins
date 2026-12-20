// Pointer review actions, refine popover, document find, and keyboard shortcuts.
(() => {
  'use strict';
  const parts = (window.MarginsEditorParts = window.MarginsEditorParts || {});
  const $ = (s) => document.querySelector(s);
  const doc = $('#doc'), pop = $('#pop'), popin = $('#popin'), scroller = $('#scroll');
  let post, lurl, tin, chgs, normalize, resolve, resolveWhere, emitPending, flushEdits, openURL, editLink, selInfo, startThread, closeThread, threads, getFolding;
  // ---------- pointer ----------
  doc.addEventListener('mousedown', (e) => { if (e.target.closest('.tools')) e.preventDefault(); });
  doc.addEventListener('click', (e) => {
    const b = e.target.closest('.tools button');
    if (b) {
      const ch = b.closest('.chg');
      if (b.dataset.a === 'chat') openRefine(ch);
      else { resolve(ch, b.dataset.a === 'ok'); normalize(); emitPending(); }
      return;
    }
    const ch = e.target.closest('.chg');
    const a = e.target.closest('a[href]');
    if (a && (e.metaKey || e.ctrlKey || !a.isContentEditable)) {
      e.preventDefault();
      openURL(a.getAttribute('href'));
      return;
    }
    if (ch && (e.metaKey || e.ctrlKey || e.shiftKey)) {
      e.preventDefault();
      ch.classList.toggle('sel');
      emitPending();
    }
  });
  $('#bar').addEventListener('click', (e) => {
    const a = e.target.closest('[data-act]'); if (!a) return;
    const act = a.dataset.act;
    if (act === 'acc-all') resolveWhere({ all: true }, true);
    else if (act === 'rej-all') resolveWhere({ all: true }, false);
    else if (act === 'acc-sel') resolveWhere({ selected: true }, true);
    else if (act === 'rej-sel') resolveWhere({ selected: true }, false);
    else if (act === 'clear-sel') { chgs().forEach((c) => c.classList.remove('sel')); emitPending(); }
  });

  // ---------- refine popover ----------
  let popFor = null;
  function openRefine(ch) {
    if (!ch) return;
    popFor = ch;
    const r = ch.getBoundingClientRect();
    pop.style.display = 'block';
    const top = Math.min(window.innerHeight - pop.offsetHeight - 10, r.top + 4);
    pop.style.top = Math.max(50, top) + 'px';
    pop.style.left = Math.max(10, Math.min(window.innerWidth - 330, r.right - 320)) + 'px';
    popin.value = '';
    popin.focus();
  }
  function closeRefine() { pop.style.display = 'none'; popFor = null; }
  function requestRefine(ch, text) {
    text = (text || '').trim();
    if (!ch || !text) return;
    closeRefine();
    ch.classList.add('refining');
    post('refine', { cid: ch.dataset.cid, step: +ch.dataset.step, instruction: text });
  }
  pop.querySelectorAll('[data-q]').forEach((b) => b.addEventListener('click', () => requestRefine(popFor, b.dataset.q)));
  popin.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') { e.preventDefault(); requestRefine(popFor, popin.value); }
    if (e.key === 'Escape') closeRefine();
  });
  document.addEventListener('mousedown', (e) => { if (popFor && !pop.contains(e.target) && !e.target.closest('.tools')) closeRefine(); });


  // ---------- document find (no mutations to document HTML or selection) ----------
  const findbar = $('#findbar'), findin = $('#findin'), findcount = $('#findcount'),
    findmarks = $('#findmarks');
  let findRanges = [], findIndex = -1, findFrame = null;

  function drawFind() {
    findmarks.replaceChildren();
    if (findbar.hidden) return;
    const origin = scroller.getBoundingClientRect();
    const fragment = document.createDocumentFragment();
    findRanges.forEach((range, index) => {
      for (const rect of range.getClientRects()) {
        if (!rect.width || !rect.height) continue;
        const mark = document.createElement('span');
        mark.className = 'findmark' + (index === findIndex ? ' active' : '');
        mark.style.left = `${rect.left - origin.left + scroller.scrollLeft}px`;
        mark.style.top = `${rect.top - origin.top + scroller.scrollTop}px`;
        mark.style.width = `${rect.width}px`;
        mark.style.height = `${rect.height}px`;
        fragment.appendChild(mark);
      }
    });
    findmarks.appendChild(fragment);
  }

  function revealFind() {
    const range = findRanges[findIndex];
    if (!range) return;
    getFolding?.()?.reveal(range.startContainer);
    const rect = range.getBoundingClientRect(), viewport = scroller.getBoundingClientRect();
    scroller.scrollBy({ top: rect.top - viewport.top - viewport.height / 2,
      left: rect.left < viewport.left || rect.right > viewport.right ? rect.left - viewport.left - 40 : 0 });
  }

  function collectFindGroups() {
    // Keep inline formatting searchable; separate paragraphs, cells, and line breaks.
    const groups = [], removalGroups = new Map();
    let group = null, lastBlock = null;
    const walker = document.createTreeWalker(doc, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    for (let node; (node = walker.nextNode());) {
      if (node.nodeType === 1) { if (node.tagName === 'BR') group = null; continue; }
      if (node.parentElement.closest('.tools,.rb,script,style,[hidden],figure[data-app]') || !node.parentElement.getClientRects().length) continue;
      const removal = node.parentElement.closest('.diff-removed');
      if (removal) {
        if (!removalGroups.has(removal)) { const value = {text: '', nodes: []}; removalGroups.set(removal, value); groups.push(value); }
        const value = removalGroups.get(removal);
        value.nodes.push({node, start: value.text.length}); value.text += node.nodeValue;
        continue;
      }
      const block = node.parentElement.closest('p,li,h1,h2,h3,h4,h5,h6,pre,blockquote,td,th,figcaption,ins,del') || node.parentElement;
      if (!group || block !== lastBlock) { group = { text: '', nodes: [] }; groups.push(group); }
      lastBlock = block;
      group.nodes.push({ node, start: group.text.length });
      group.text += node.nodeValue;
    }
    return groups;
  }

  function updateFind(reveal = false) {
    findRanges = [];
    if (!findbar.hidden && findin.value) {
      const escaped = findin.value.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
      for (const group of collectFindGroups()) {
        const pattern = new RegExp(escaped, 'gi');
        for (let match; (match = pattern.exec(group.text));) {
          const start = match.index, end = start + match[0].length;
          const a = group.nodes.find(x => x.start + x.node.length > start);
          const b = group.nodes.find(x => x.start + x.node.length >= end);
          const range = document.createRange();
          range.setStart(a.node, start - a.start);
          range.setEnd(b.node, end - b.start);
          findRanges.push(range);
        }
      }
    }
    findIndex = findRanges.length ? Math.max(0, Math.min(findIndex, findRanges.length - 1)) : -1;
    findcount.textContent = findin.value ? (findRanges.length ? `${findIndex + 1} of ${findRanges.length}` : 'No matches') : '';
    $('#findprev').disabled = $('#findnext').disabled = !findRanges.length;
    if (reveal) revealFind();
    drawFind();
  }

  function scheduleFind() {
    if (findbar.hidden || findFrame !== null) return;
    findFrame = requestAnimationFrame(() => { findFrame = null; updateFind(); });
  }
  function showFind() {
    findbar.hidden = false;
    threads.layoutOutline();
    findin.focus();
    findin.select();
    updateFind(true);
  }
  function findNext(backward = false) {
    if (findbar.hidden) { showFind(); return; }
    updateFind();
    if (!findRanges.length) return;
    findIndex = (findIndex + (backward ? -1 : 1) + findRanges.length) % findRanges.length;
    findcount.textContent = `${findIndex + 1} of ${findRanges.length}`;
    revealFind();
    drawFind();
  }
  function closeFind() {
    findbar.hidden = true;
    threads.layoutOutline();
    findRanges = [];
    findmarks.replaceChildren();
    doc.focus();
  }
  findin.addEventListener('input', () => { findIndex = -1; updateFind(true); });
  $('#findprev').addEventListener('click', () => findNext(true));
  $('#findnext').addEventListener('click', () => findNext());
  $('#findclose').addEventListener('click', closeFind);
  document.addEventListener('keydown', (e) => {
    if ((e.metaKey || e.ctrlKey) && !e.altKey && ['f', 'g'].includes(e.key.toLowerCase())) {
      e.preventDefault(); e.stopImmediatePropagation();
      if (e.key.toLowerCase() === 'f') showFind(); else findNext(e.shiftKey);
    } else if (!findbar.hidden && (e.key === 'Escape' || (e.key === 'Enter' && findbar.contains(e.target)))) {
      e.preventDefault(); e.stopImmediatePropagation();
      if (e.key === 'Escape') closeFind(); else findNext(e.shiftKey);
    } else if (findbar.contains(e.target)) {
      // Typing in the search field must not trigger single-letter review commands.
      e.stopImmediatePropagation();
    }
  }, true);
  new MutationObserver(records => { if (!window.MarginsLiveApps?.internal(records)) scheduleFind(); }).observe(doc, { childList: true, characterData: true, subtree: true });
  new ResizeObserver(scheduleFind).observe(doc);
  scroller.addEventListener('scroll', scheduleFind, true);
  window.addEventListener('resize', scheduleFind);

  // ---------- keyboard review ----------
  let cur = -1;
  function move(d) {
    const all = chgs(); if (!all.length) return;
    all.forEach((c) => c.classList.remove('cur'));
    cur = Math.max(0, Math.min(all.length - 1, (cur < 0 && d < 0 ? all.length : cur) + d));
    all[cur].classList.add('cur');
    all[cur].scrollIntoView({ block: 'center', behavior: 'smooth' });
  }
  // Runs the paragraph at the caret as an agent prompt (⌘↩ on macOS; a toolbar action on touch devices).
  function submitCurrentParagraph() {
    if (doc.classList.contains('ro')) return false;
    const node = getSelection()?.focusNode;
    const el = node && (node.nodeType === 1 ? node : node.parentElement);
    if (!el || !doc.contains(el) || el.closest('[contenteditable="false"],.tools')) return false;
    const paragraph = el.closest('p,li,h1,h2,h3,h4,h5,h6,pre,blockquote,td,th');
    const text = paragraph && doc.contains(paragraph) ? paragraph.innerText.trim() : '';
    if (!text) return false;
    flushEdits();
    normalize();
    let block = paragraph;
    while (block.parentElement && block.parentElement !== doc) block = block.parentElement;
    if (!block.dataset.bid) return false;
    const quote = (block.innerText || block.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 2000);
    post('submitParagraph', { text, blockId: block.dataset.bid, quote });
    return true;
  }
  function submitParagraphShortcut(e) {
    e.preventDefault();
    if (e.repeat || e.isComposing) return;
    submitCurrentParagraph();
  }
  function handleReviewKey(e) {
    if (e.metaKey || e.ctrlKey || e.altKey || doc.classList.contains('ro')) return;
    const all = chgs(), c = all[cur], k = e.key.toLowerCase();
    if (k === 'j' || k === 'k') { e.preventDefault(); move(k === 'j' ? 1 : -1); }
    else if (k === 'x' && c) { e.preventDefault(); c.classList.toggle('sel'); emitPending(); }
    else if ((k === 'a' || k === 'r') && c) {
      e.preventDefault();
      resolve(c, k === 'a'); normalize(); emitPending();
      const rest = chgs(); if (rest.length) { cur = Math.min(cur, rest.length - 1) - 1; move(1); } else cur = -1;
    } else if (k === 'c' && c) { e.preventDefault(); openRefine(c); }
    else if (k === 'escape') { closeThread(); closeRefine(); chgs().forEach((x) => x.classList.remove('cur', 'sel')); cur = -1; emitPending(); }
  }
  function isIgnoredKeyTarget(target) {
    return target === popin || target === lurl || target === tin ||
      Boolean(target.closest('input,textarea,select,[role="dialog"],[role="menu"]'));
  }
  function handleHeadingFoldShortcut(e) {
    if (!e.metaKey || !e.ctrlKey || e.altKey) return false;
    const folding = getFolding?.();
    if (!folding) return false;
    if (e.shiftKey) {
      if (e.key === 'ArrowLeft') { e.preventDefault(); folding.foldAll(); return true; }
      if (e.key === 'ArrowRight') { e.preventDefault(); folding.unfoldAll(); return true; }
      return false;
    }
    if (e.key === 'ArrowUp') { e.preventDefault(); folding.navigateHeading(-1); return true; }
    if (e.key === 'ArrowDown') { e.preventDefault(); folding.navigateHeading(1); return true; }
    if (e.key === 'ArrowLeft') { e.preventDefault(); folding.foldCurrent(); return true; }
    if (e.key === 'ArrowRight') { e.preventDefault(); folding.unfoldCurrent(); return true; }
    if (e.key === '/' || e.code === 'Slash') { e.preventDefault(); folding.toggleFoldCurrent(); return true; }
    return false;
  }
  function handleCommandShortcut(e) {
    if (handleHeadingFoldShortcut(e)) return true;
    const cmdOnly = (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey;
    if (e.key === 'Enter' && e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && doc.contains(e.target)) {
      submitParagraphShortcut(e); return true;
    }
    if (!cmdOnly) return false;
    const key = e.key.toLowerCase();
    if (key === 'j') { const i = selInfo(); if (i) { e.preventDefault(); startThread(i); } return true; }
    if (key === 'k' && e.target.isContentEditable) { e.preventDefault(); editLink(); return true; }
    return false;
  }
  document.addEventListener('keydown', (e) => {
    if (isIgnoredKeyTarget(e.target) || handleCommandShortcut(e)) return;
    if (e.target.isContentEditable) {
      if (e.key === 'Escape') { if (threads.hasOpenThread()) { closeThread(); return; } doc.blur(); getSelection().removeAllRanges(); flushEdits(); }
      return;
    }
    handleReviewKey(e);
  });
  if (window.visualViewport) {
    const syncKeyboardInset = () => {
      const inset = Math.max(0, window.innerHeight - window.visualViewport.height - window.visualViewport.offsetTop);
      document.documentElement.style.setProperty('--kb-inset', `${Math.round(inset)}px`);
    };
    window.visualViewport.addEventListener('resize', syncKeyboardInset);
    window.visualViewport.addEventListener('scroll', syncKeyboardInset);
  }
  parts.initFindAndKeys = (ctx) => {
    ({
      post, lurl, tin, chgs, normalize,
      resolve, resolveWhere, emitPending, flushEdits, openURL, editLink,
      selInfo, startThread, closeThread, threads, getFolding,
    } = ctx);
    return {
      openRefine, closeRefine, drawFind, updateFind, scheduleFind, showFind, findNext, submitCurrentParagraph,
      resetCur: () => { cur = -1; },
    };
  };
})();
