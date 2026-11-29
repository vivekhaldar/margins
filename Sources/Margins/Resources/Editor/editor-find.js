// Non-mutating document find bar and highlight overlay for the Margins editor.
(() => {
  'use strict';

  function create({ $, doc, scroller, formatbar, layoutOutline }) {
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
      const rect = range.getBoundingClientRect(), viewport = scroller.getBoundingClientRect();
      scroller.scrollBy({
        top: rect.top - viewport.top - viewport.height / 2,
        left: rect.left < viewport.left || rect.right > viewport.right ? rect.left - viewport.left - 40 : 0,
      });
    }

    function collectTextGroups() {
      const groups = [];
      const removalGroups = new Map();
      let group = null, lastBlock = null;
      const walker = document.createTreeWalker(doc, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
      for (let node; (node = walker.nextNode());) {
        if (node.nodeType === 1) {
          if (node.tagName === 'BR') group = null;
          continue;
        }
        if (node.parentElement.closest('.tools,.rb,script,style,[hidden]') || !node.parentElement.getClientRects().length) continue;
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
        for (const group of collectTextGroups()) {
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
      layoutOutline();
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
      layoutOutline();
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
        e.stopImmediatePropagation();
      }
    }, true);
    new MutationObserver(scheduleFind).observe(doc, { childList: true, characterData: true, subtree: true });
    new ResizeObserver(scheduleFind).observe(doc);
    const headerObserver = new ResizeObserver(layoutOutline);
    headerObserver.observe($('#bar'));
    headerObserver.observe(formatbar);
    headerObserver.observe(findbar);
    scroller.addEventListener('scroll', scheduleFind, true);
    window.addEventListener('resize', scheduleFind);

    return { showFind, findNext, closeFind, scheduleFind };
  }

  window.MarginsEditorFind = { create };
})();
