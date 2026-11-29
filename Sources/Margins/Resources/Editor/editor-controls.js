// Author formatting toolbar, shortcuts, and keyboard review navigation for the Margins editor.
(() => {
  'use strict';

  function create(ctx) {
    const { $, doc, pop, popin, post, trackedDiff, hygiene, media, threads,
      prepareTypingParagraph, noteEdit, flushEdits, resolve, emitPending } = ctx;
    const { chgs, syncChecklists, normalize } = hygiene;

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

    // ---------- author formatting ----------
    const formatbar = $('#formatbar');
    let formatRange = null;

    function editableRange(range) {
      if (!range || doc.classList.contains('ro')) return false;
      const element = n => n.nodeType === 1 ? n : n.parentElement;
      return [range.startContainer, range.endContainer].every(n => doc.contains(n) &&
        !element(n).closest('[contenteditable="false"],.tools')) &&
        ![...doc.querySelectorAll('.chg > del,.tools')].some(el => range.intersectsNode(el));
    }

    document.addEventListener('selectionchange', () => {
      const sel = getSelection();
      if (sel.rangeCount && editableRange(sel.getRangeAt(0))) formatRange = sel.getRangeAt(0).cloneRange();
      formatbar.querySelectorAll('[data-format]').forEach(button => {
        const command = button.dataset.format;
        if (['bold', 'italic', 'underline'].includes(command))
          button.setAttribute('aria-pressed', String(document.queryCommandState(command)));
      });
    });

    function format(command) {
      const commands = {bold:'bold', italic:'italic', underline:'underline', bullets:'insertUnorderedList',
        numbers:'insertOrderedList', removeFormat:'removeFormat'};
      const active = document.activeElement;
      if (active !== document.body && !doc.contains(active) && !formatbar.contains(active)) return;
      const sel = getSelection();
      let range = sel.rangeCount ? sel.getRangeAt(0) : null;
      if (!range || !doc.contains(range.commonAncestorContainer)) range = formatRange;
      if (!editableRange(range) || !range.startContainer.isConnected) return;
      doc.focus(); sel.removeAllRanges(); sel.addRange(range);
      trackedDiff?.suspend();
      range = sel.getRangeAt(0);
      const el = n => n.nodeType === 1 ? n : n.parentElement;
      const lists = () => [...doc.querySelectorAll('ul,ol')].filter(list =>
        list.contains(sel.anchorNode) || (!sel.isCollapsed && sel.getRangeAt(0).intersectsNode(list)));
      if (command === 'toggleCheck') {
        const items = [...doc.querySelectorAll('ul[data-task] > li')].filter(li =>
          li.contains(sel.anchorNode) || (!sel.isCollapsed && range.intersectsNode(li)));
        const boxes = items.map(li => li.querySelector(':scope > input[type=checkbox]')).filter(Boolean);
        const checked = boxes.some(box => !box.checked);
        boxes.forEach(box => { box.checked = checked; box.toggleAttribute('checked', checked); });
      } else if (command === 'checklist') {
        if (!el(sel.anchorNode).closest('ul,ol')) document.execCommand('insertUnorderedList');
        else if (el(sel.anchorNode).closest('ol')) document.execCommand('insertUnorderedList');
        const targets = lists().filter(list => list.tagName === 'UL');
        const remove = targets.length && targets.every(list => list.hasAttribute('data-task'));
        targets.forEach(list => {
          list.toggleAttribute('data-task', !remove);
          if (remove) list.querySelectorAll(':scope > li > input[type=checkbox]').forEach(box => box.remove());
        });
        syncChecklists();
      } else if (commands[command]) {
        if (command === 'bullets' || command === 'numbers') {
          lists().forEach(list => {
            list.removeAttribute('data-task');
            list.querySelectorAll(':scope > li > input[type=checkbox]').forEach(box => box.remove());
          });
        }
        document.execCommand(commands[command], false, null);
      } else return;
      noteEdit(); normalize(); media.scheduleOutline();
      formatRange = sel.rangeCount ? sel.getRangeAt(0).cloneRange() : null;
    }

    formatbar.addEventListener('mousedown', e => e.preventDefault());
    formatbar.addEventListener('click', e => {
      const button = e.target.closest('[data-format]');
      if (button) format(button.dataset.format);
    });
    doc.addEventListener('click', e => {
      if (!e.target.matches('input[type=checkbox]')) return;
      if (doc.classList.contains('ro') || e.target.closest('.chg > del')) { e.preventDefault(); return; }
      e.target.toggleAttribute('checked', e.target.checked);
      noteEdit(e.target);
    });
    doc.addEventListener('keydown', e => {
      if (!e.metaKey && !e.ctrlKey && (e.key.length === 1 || e.key === 'Enter')) prepareTypingParagraph();
      if ((e.metaKey || e.ctrlKey) && !e.altKey) {
        const key = e.key.toLowerCase();
        const command = e.shiftKey ? ({'7':'numbers', '&':'numbers', '8':'bullets', '*':'bullets',
          '9':'checklist', '(':'checklist', 'x':'toggleCheck'}[key]) : ({b:'bold', i:'italic', u:'underline'}[key]);
        if (command) { e.preventDefault(); format(command); }
      } else if (e.metaKey && e.altKey && e.key === '0') { e.preventDefault(); format('removeFormat'); }
      else if (e.key === 'Enter' && !e.shiftKey && !e.metaKey && !e.ctrlKey && !e.altKey) {
        const n = getSelection().anchorNode;
        const li = n && (n.nodeType === 1 ? n : n.parentElement).closest('ul[data-task] > li');
        if (li && !li.textContent.trim()) li.querySelector(':scope > input[type=checkbox]')?.remove();
      }
    });

    // ---------- keyboard review ----------
    let cur = -1;
    function move(d) {
      const all = chgs(); if (!all.length) return;
      all.forEach((c) => c.classList.remove('cur'));
      cur = Math.max(0, Math.min(all.length - 1, (cur < 0 && d < 0 ? all.length : cur) + d));
      all[cur].classList.add('cur');
      all[cur].scrollIntoView({ block: 'center', behavior: 'smooth' });
    }
    function submitCurrentParagraph() {
      const s = getSelection();
      const node = s && s.focusNode;
      const el = node && (node.nodeType === 1 ? node : node.parentElement);
      if (!el || !doc.contains(el) || el.closest('[contenteditable="false"],.tools')) return;
      const paragraph = el.closest('p,li,h1,h2,h3,h4,h5,h6,pre,blockquote,td,th');
      if (!paragraph || !doc.contains(paragraph)) return;
      const text = paragraph.innerText.trim();
      if (!text) return;
      flushEdits();
      normalize();
      let block = paragraph;
      while (block.parentElement && block.parentElement !== doc) block = block.parentElement;
      if (!block.dataset.bid) return;
      post('submitParagraph', { text, blockId: block.dataset.bid });
    }

    document.addEventListener('keydown', (e) => {
      if (e.target === popin || e.target === media.lurl || e.target === threads.tin || e.target.closest('input,textarea,select,[role="dialog"],[role="menu"]')) return;
      if (e.key === 'Enter' && e.metaKey && !e.ctrlKey && !e.altKey && !e.shiftKey && doc.contains(e.target)) {
        e.preventDefault();
        if (!e.repeat && !e.isComposing && !doc.classList.contains('ro')) submitCurrentParagraph();
        return;
      }
      if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'j') {
        const i = threads.selInfo();
        if (i) { e.preventDefault(); threads.startThread(i); }
        return;
      }
      if ((e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'k' && e.target.isContentEditable) {
        e.preventDefault();
        media.editLink();
        return;
      }
      if (e.target.isContentEditable) {
        if (e.key === 'Escape') { if (threads.hasOpenThread()) { threads.closeThread(); return; } doc.blur(); getSelection().removeAllRanges(); flushEdits(); }
        return;
      }
      if (e.metaKey || e.ctrlKey || e.altKey || doc.classList.contains('ro')) return;
      const all = chgs(), c = all[cur], k = e.key.toLowerCase();
      if (k === 'j') { e.preventDefault(); move(1); }
      else if (k === 'k') { e.preventDefault(); move(-1); }
      else if (k === 'x' && c) { e.preventDefault(); c.classList.toggle('sel'); emitPending(); }
      else if ((k === 'a' || k === 'r') && c) {
        e.preventDefault();
        resolve(c, k === 'a'); normalize(); emitPending();
        const rest = chgs(); if (rest.length) { cur = Math.min(cur, rest.length - 1) - 1; move(1); } else cur = -1;
      } else if (k === 'c' && c) { e.preventDefault(); openRefine(c); }
      else if (k === 'escape') { threads.closeThread(); closeRefine(); chgs().forEach((x) => x.classList.remove('cur', 'sel')); cur = -1; emitPending(); }
    });

    return { formatbar, format, openRefine, closeRefine, clearFormatRange: () => { formatRange = null; }, resetCur: () => { cur = -1; } };
  }

  window.MarginsEditorControls = { create };
})();
