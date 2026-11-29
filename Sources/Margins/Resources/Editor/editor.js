// Margins editor: a contenteditable document with block-level tracked changes.
// Swift drives it through window.margins.*; it reports back via webkit.messageHandlers.margins.
(() => {
  'use strict';
  const $ = (s) => document.querySelector(s);
  const doc = $('#doc');
  const scroller = $('#scroll');
  const pop = $('#pop');
  const popin = $('#popin');
  const trackedDiff = window.MarginsTrackedDiff?.create(doc);
  let annotations = null;
  let nativeSession = null;

  const post = (type, data = {}) => {
    const msg = Object.assign({ type }, data);
    if (nativeSession) msg.documentSession = nativeSession;
    if (annotations && ['edited', 'reviewed'].includes(type)) msg.annotations = annotations.snapshot();
    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.margins;
    if (h) h.postMessage(msg);
    else (window.__marginsLog = window.__marginsLog || []).push(msg); // standalone/debug
  };

  document.execCommand('defaultParagraphSeparator', false, 'p');

  // Transient run state stays outside document HTML and supports concurrent prompts.
  const paragraphRuns = new Map();
  function drawParagraphRuns() {
    const active = new Set(paragraphRuns.values());
    doc.querySelectorAll('.paragraph-working').forEach(el => { el.classList.remove('paragraph-working'); if (!el.className) el.removeAttribute('class'); });
    hygiene.tops().forEach(el => {
      el.classList.toggle('paragraph-working', !doc.classList.contains('ro') && active.has(el.dataset.bid));
      if (el.getAttribute('class') === '') el.removeAttribute('class');
    });
  }

  function tools() {
    const t = document.createElement('span');
    t.className = 'tools';
    t.contentEditable = 'false';
    t.innerHTML = '<button class="ok" data-a="ok" title="Accept (A)">✓</button>' +
      '<button class="no" data-a="no" title="Reject (R)">✕</button>' +
      '<button class="chat" data-a="chat" title="Refine this change (C)">💬</button>';
    return t;
  }

  const hygiene = window.MarginsEditorHygiene.create({
    doc, trackedDiff, getAnnotations: () => annotations, tools, drawParagraphRuns,
  });
  const { newBid, newCid, bumpSeq, isChg, tops, chgs, byBid, byCid, insOf, delOf,
    syncChecklists, blocksFrom, sanitize, clean, squash, blockHTML, blockState, editConflict,
    normalize, currentHTML, sectionOf } = hygiene;

  // ---------- tracked changes ----------
  function makeChg(step, kind, delHTML, insHTML, bid) {
    const ch = document.createElement('div');
    ch.className = 'chg';
    ch.dataset.cid = newCid();
    ch.dataset.step = String(step);
    ch.dataset.bid = bid || newBid();
    ch.dataset.kind = kind;
    const del = document.createElement('del'); del.contentEditable = 'false'; del.innerHTML = delHTML || '';
    const ins = document.createElement('ins'); ins.innerHTML = insHTML || '';
    ch.append(del, ins, tools());
    return ch;
  }

  function flash(el) { el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash'); setTimeout(() => el.classList.remove('flash'), 1500); }

  function applyEdits(step, edits, direct, options = {}) {
    normalize();
    annotations?.sync({silent: true});
    const targets = (edits || []).filter(e => !(e.op === 'insertAfter' && (!e.blockId || e.blockId === '^'))).map(e => e.blockId);
    const conflict = edits?.length ? editConflict(options, targets, direct) : null;
    if (conflict) return conflict;
    const selection = getSelection();
    const editingElsewhere = document.activeElement === doc && selection?.rangeCount && doc.contains(selection.anchorNode) &&
      targets.every(id => { const el = byBid(id); return !el || !selection.getRangeAt(0).intersectsNode(el); });
    const missing = [], touched = [], lastAfter = {};
    for (const e of edits || []) {
      const html = sanitize(e.html || '');
      if (e.op === 'insertAfter') {
        const key = e.blockId || '^';
        let anchor = lastAfter[key] || (key === '^' ? null : byBid(key));
        if (key !== '^' && !anchor) { missing.push(key); anchor = doc.lastElementChild; }
        if (!html) continue;
        const nodes = direct ? blocksFrom(html) : [makeChg(step, 'insert', '', html)];
        const ref = anchor ? anchor.nextSibling : doc.firstChild;
        nodes.forEach((n) => doc.insertBefore(n, ref));
        lastAfter[key] = nodes[nodes.length - 1];
        touched.push(...nodes);
        continue;
      }
      const el = byBid(e.blockId);
      if (!el) { missing.push(e.blockId); continue; }
      if (e.op === 'replace') {
        if (squash(blockHTML(el)) === squash(html)) continue;
        if (direct) {
          const nodes = blocksFrom(html);
          if (nodes[0] && nodes[0].nodeType === 1) nodes[0].dataset.bid = el.dataset.bid;
          el.replaceWith(...nodes); touched.push(...nodes);
        } else if (isChg(el)) {
          insOf(el).innerHTML = html;
          el.dataset.step = String(step);
          el.dataset.kind = delOf(el).innerHTML.trim() ? 'replace' : 'insert';
          touched.push(el);
        } else {
          const ch = makeChg(step, 'replace', el.outerHTML, html, el.dataset.bid);
          el.replaceWith(ch); touched.push(ch);
        }
      } else if (e.op === 'delete') {
        if (direct) { annotations?.detachBlock(el.dataset.bid); el.remove(); }
        else if (isChg(el)) {
          if (!delOf(el).innerHTML.trim()) el.remove();
          else { insOf(el).innerHTML = ''; el.dataset.kind = 'delete'; el.dataset.step = String(step); touched.push(el); }
        } else {
          const ch = makeChg(step, 'delete', el.outerHTML, '', el.dataset.bid);
          el.replaceWith(ch); touched.push(ch);
        }
      }
    }
    normalize();
    annotations?.sync({origin: 'agent', runId: options.runId, parentRunId: options.parentRunId, silent: true});
    const els = touched.filter((n) => n.nodeType === 1 && n.isConnected);
    els.forEach(flash);
    if (els[0] && !editingElsewhere) els[0].scrollIntoView({ block: 'center', behavior: 'smooth' });
    emitPending();
    return { html: currentHTML(), annotations: annotations?.snapshot(), missing, changes: els.filter(isChg).length };
  }

  // ---------- review ----------
  let rev = { ok: 0, no: 0, secs: new Set() }, revTimer = null;
  function noteReview(ch, ok) {
    rev[ok ? 'ok' : 'no']++;
    rev.secs.add(sectionOf(ch));
    clearTimeout(revTimer);
    revTimer = setTimeout(flushReview, 700);
  }
  function flushReview() {
    clearTimeout(revTimer);
    if (!rev.ok && !rev.no) return;
    post('reviewed', { accepted: rev.ok, rejected: rev.no, sections: [...rev.secs], html: currentHTML() });
    rev = { ok: 0, no: 0, secs: new Set() };
  }

  function resolve(ch, ok) {
    if (!ch || !ch.isConnected || doc.classList.contains('ro')) return;
    trackedDiff?.suspend();
    annotations?.sync({silent: true});
    annotations?.resolveChange(ch.dataset.bid, ok);
    noteReview(ch, ok);
    const src = ok ? insOf(ch) : delOf(ch);
    if (src) window.MarginsTrackedDiff?.strip(src);
    const nodes = src ? [...src.childNodes] : [];
    if (ok) {
      let first = true;
      nodes.forEach((n) => { if (n.nodeType === 1) { if (first) { n.dataset.bid = ch.dataset.bid; first = false; } else n.removeAttribute('data-bid'); } });
    }
    ch.replaceWith(...nodes);
  }

  function select(filter) {
    filter = filter || {};
    if (filter.all) return chgs();
    if (filter.step != null) return chgs().filter((c) => c.dataset.step === String(filter.step));
    if (filter.selected) return chgs().filter((c) => c.classList.contains('sel'));
    if (filter.cid) return chgs().filter((c) => c.dataset.cid === filter.cid);
    return [];
  }
  function resolveWhere(filter, ok) {
    if (doc.classList.contains('ro')) return {count: 0, html: live?.html || currentHTML(), annotations: live?.annotations || annotations?.snapshot()};
    const list = select(filter);
    list.forEach((c) => resolve(c, ok));
    controls.resetCur();
    normalize();
    emitPending();
    return { count: list.length, html: currentHTML(), annotations: annotations?.snapshot() };
  }

  function emitPending() {
    annotations?.sync({silent: true});
    const all = chgs(), byStep = {};
    all.forEach((c) => { byStep[c.dataset.step] = (byStep[c.dataset.step] || 0) + 1; });
    const selected = all.filter((c) => c.classList.contains('sel')).length;
    $('#pending').textContent = all.length ? `${all.length} pending change${all.length > 1 ? 's' : ''}` : 'No pending changes';
    $('#accAll').disabled = $('#rejAll').disabled = !all.length;
    $('#selbar').classList.toggle('on', selected > 0);
    $('#selcount').textContent = `${selected} selected`;
    post('pending', { total: all.length, byStep, selected });
    media.scheduleOutline();
    threads.scheduleMarks();
  }

  // ---------- inline edits ----------
  let editSecs = new Set(), editTimer = null;
  let annotationInput = null, annotationPaste = null;
  function prepareTypingParagraph() {
    const nativeSelection = getSelection();
    if (!doc.firstChild && !doc.classList.contains('ro') && nativeSelection?.isCollapsed && nativeSelection.anchorNode === doc) {
      const p = document.createElement('p'); p.append(document.createElement('br')); doc.append(p);
      nativeSelection.setPosition(p, 0);
      normalize();
    }
  }
  doc.addEventListener('compositionstart', prepareTypingParagraph);
  function captureAnnotationInput(e) {
    annotations?.sync({silent: true});
    const selection = annotations?.selectionFromDOM(), caret = annotations?.getCaretOffset();
    const priorState = annotations?.getState();
    if (/^delete/.test(e.inputType || '') && selection) annotations.detachDeleted(selection.start, selection.end);
    const parentRuns = new Set((priorState?.spans || []).filter(span => selection ? span.start < selection.end && span.end > selection.start : span.start < caret && span.end > caret).map(span => span.runId || span.parentRunId).filter(Boolean));
    annotationInput = {history: e.inputType === 'historyUndo' ? 'undo' : e.inputType === 'historyRedo' ? 'redo' : null,
      origin: annotationPaste || /insertFrom(Paste|Drop)/.test(e.inputType || '') ? 'pasted' : 'author',
      inputType: e.inputType || '',
      edit: /^(insert|delete)/.test(e.inputType || '') && caret != null ? {
        start: selection ? selection.start : caret, end: selection ? selection.end : caret,
        length: priorState.text.length, priorSpans: priorState.spans, priorComments: priorState.comments
      } : null,
      parentRunId: parentRuns.size === 1 ? [...parentRuns][0] : undefined,
      insertion: /^insert/.test(e.inputType || '') && !/^insertLink/.test(e.inputType || '') && caret != null ?
        {start: selection ? selection.start : caret, end: selection ? selection.end : caret, length: priorState.text.length} : null};
  }
  doc.addEventListener('beforeinput', captureAnnotationInput);
  function noteEdit(node) {
    if (!node) { const s = getSelection(); node = s && s.anchorNode; }
    editSecs.add(sectionOf(node));
    clearTimeout(editTimer);
    editTimer = setTimeout(flushEdits, 1500);
  }
  doc.addEventListener('input', (e) => {
    syncChecklists();
    if (e.inputType === 'insertParagraph') {
      const node = getSelection().anchorNode;
      const el = node && (node.nodeType === 1 ? node : node.parentElement);
      const box = el && el.closest('li')?.querySelector(':scope > input[type=checkbox]');
      if (box) { box.checked = false; box.removeAttribute('checked'); }
    }
    normalize();
    const synced = annotations?.sync(Object.assign({silent: true}, annotationInput || {}));
    if (annotationInput?.edit && annotations) {
      const edit = annotationInput.edit, delta = annotations.getState().text.length - edit.length;
      if (/^delete/.test(annotationInput.inputType) && edit.start === edit.end && delta < 0) {
        if (/Backward/.test(annotationInput.inputType)) edit.start = Math.max(0, edit.start + delta);
        else edit.end = edit.end - delta;
      }
      const length = Math.max(0, delta + edit.end - edit.start);
      const removed = edit.priorComments.filter(comment => !comment.detached && comment.start >= edit.start && comment.end <= edit.end && comment.end > comment.start).map(comment => ({id: comment.id, quote: comment.anchor.quote}));
      annotations.reconcileReplacement(edit.start, edit.start + length, removed);
      annotations.applyExactEdit(edit.priorSpans, edit.start, edit.end, length, annotationInput.origin, annotationInput.parentRunId, !synced);
    }
    if (annotationPaste && annotations && (annotationPaste.kind !== 'drop' || e.inputType === 'insertFromDrop')) {
      const current = annotations.getState().text;
      let start = annotationPaste.kind === 'drop' && annotationInput?.insertion ? annotationInput.insertion.start : annotationPaste.start;
      let suffix = 0;
      while (suffix < annotationPaste.after.length && suffix < current.length - start &&
        annotationPaste.after[annotationPaste.after.length - suffix - 1] === current[current.length - suffix - 1]) suffix++;
      const end = current.length - suffix;
      if (annotationPaste.payload) annotations.applyClipboard(annotationPaste.payload, start, end);
      else if (!annotationInput?.insertion) annotations.markOrigin(start, end, 'pasted', !synced);
      annotationPaste = null;
    }
    annotationInput = null;
    noteEdit(); media.syncLinkPop(); media.scheduleOutline();
  });
  function flushEdits() {
    clearTimeout(editTimer);
    if (!editSecs.size) return;
    const sections = [...editSecs];
    editSecs = new Set();
    normalize();
    annotations?.sync({silent: true});
    post('edited', { sections, html: currentHTML() });
    emitPending();
  }

  // ---------- sub-modules ----------
  const media = window.MarginsEditorMedia.create({
    $, doc, scroller, post, trackedDiff, hygiene, getAnnotations: () => annotations,
    captureAnnotationInput,
    setAnnotationPaste: (v) => { annotationPaste = v; },
    setAnnotationInput: (v) => { annotationInput = v; },
    noteEdit, flash,
  });
  let controls = null;
  const threads = window.MarginsEditorThreads.create({
    $, doc, scroller, post, hygiene, hideLinkPop: media.hideLinkPop, closeRefine: () => controls?.closeRefine(),
  });
  controls = window.MarginsEditorControls.create({
    $, doc, pop, popin, post, trackedDiff, hygiene, media, threads,
    prepareTypingParagraph, noteEdit, flushEdits, resolve, emitPending,
  });
  const find = window.MarginsEditorFind.create({
    $, doc, scroller, formatbar: controls.formatbar, layoutOutline: media.layoutOutline,
  });

  // ---------- pointer ----------
  doc.addEventListener('mousedown', (e) => { if (e.target.closest('.tools')) e.preventDefault(); });
  doc.addEventListener('click', (e) => {
    const b = e.target.closest('.tools button');
    if (b) {
      const ch = b.closest('.chg');
      if (b.dataset.a === 'chat') controls.openRefine(ch);
      else { resolve(ch, b.dataset.a === 'ok'); normalize(); emitPending(); }
      return;
    }
    const ch = e.target.closest('.chg');
    const a = e.target.closest('a[href]');
    if (a && (e.metaKey || e.ctrlKey || !a.isContentEditable)) {
      e.preventDefault();
      media.openURL(a.getAttribute('href'));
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

  // ---------- preview of historical versions ----------
  let live = null;
  function preview(html, annotationState) {
    flushEdits();
    flushReview();
    if (live === null) live = {html: currentHTML(), annotations: annotations?.snapshot()};
    doc.innerHTML = html;
    doc.contentEditable = 'false';
    doc.classList.add('ro');
    trackedDiff?.refresh();
    annotations?.load(annotationState);
    document.body.classList.add('previewing');
    controls.closeRefine();
    threads.closeThread();
    threads.hideChip();
    media.hideLinkPop();
    media.buildOutline();
    threads.drawMarks();
  }
  function endPreview() {
    if (live === null) return;
    const saved = live;
    doc.innerHTML = saved.html;
    live = null;
    doc.contentEditable = 'true';
    doc.classList.remove('ro');
    document.body.classList.remove('previewing');
    normalize();
    annotations?.load(saved.annotations);
    emitPending();
  }

  // ---------- API for Swift ----------
  window.margins = {
    format: controls.format,
    load(html, annotationState, session) {
      if (session != null) nativeSession = session;
      clearTimeout(editTimer); editSecs = new Set();
      clearTimeout(revTimer); rev = {ok: 0, no: 0, secs: new Set()};
      annotationInput = null; annotationPaste = null;
      live = null;
      controls.clearFormatRange();
      threads.closeThread();
      doc.innerHTML = html || '';
      doc.contentEditable = 'true';
      doc.classList.remove('ro');
      document.body.classList.remove('previewing');
      bumpSeq();
      normalize();
      annotations?.load(annotationState);
      emitPending();
      return currentHTML();
    },
    setParagraphWorking(step, blockId) {
      if (blockId) paragraphRuns.set(step, blockId);
      else paragraphRuns.delete(step);
      drawParagraphRuns();
    },
    flushForSave: () => { flushEdits(); flushReview(); },
    snapshot: () => { flushEdits(); annotations?.sync({silent: true}); return live ? JSON.parse(JSON.stringify(live)) : {html: currentHTML(), annotations: annotations?.snapshot()}; },
    html: () => { flushEdits(); return currentHTML(); },
    getBlocks() {
      endPreview();
      flushEdits();
      normalize();
      annotations?.sync({silent: true});
      const s = getSelection();
      let focus = [];
      if (s && s.rangeCount && !s.isCollapsed) {
        const r = s.getRangeAt(0);
        if (doc.contains(r.commonAncestorContainer)) focus = tops().filter((el) => r.intersectsNode(el)).map((el) => el.dataset.bid);
      }
      const blocks = tops().filter((el) => el.dataset.bid)
        .map((el) => ({ id: el.dataset.bid, html: blockHTML(el), pending: isChg(el) }))
        .filter((b) => b.html);
      const blockStates = Object.fromEntries(tops().filter(el => el.dataset.bid).map(el => [el.dataset.bid, blockState(el)]));
      return { blocks, focus, blockStates, revision: annotations?.state.revision || 0 };
    },
    applyEdits(step, edits, direct, options) { endPreview(); flushEdits(); return applyEdits(step, edits, !!direct, options); },
    accept: (filter) => resolveWhere(filter, true),
    reject: (filter) => resolveWhere(filter, false),
    refineContext(cid) {
      const ch = byCid(cid); if (!ch) return null;
      annotations?.sync({silent: true});
      return { blockId: ch.dataset.bid, step: +ch.dataset.step, original: clean(delOf(ch)).innerHTML.trim(), proposed: clean(insOf(ch)).innerHTML.trim(), blockStates: {[ch.dataset.bid]: blockState(ch)}, revision: annotations?.state.revision || 0 };
    },
    applyRefinement(cid, html, count, options = {}) {
      endPreview(); flushEdits();
      const ch = byCid(cid); if (!ch) return null;
      annotations?.sync({silent: true});
      const conflict = editConflict(options, [ch.dataset.bid]);
      if (conflict) return conflict;
      ch.classList.remove('refining');
      const h = sanitize(html);
      insOf(ch).innerHTML = h;
      if (h && ch.dataset.kind === 'delete') ch.dataset.kind = delOf(ch).innerHTML.trim() ? 'replace' : 'insert';
      let rb = ch.querySelector(':scope > .rb');
      if (!rb) { rb = document.createElement('span'); rb.className = 'rb'; rb.contentEditable = 'false'; ch.appendChild(rb); }
      rb.textContent = '↻' + count;
      rb.title = `Refined ${count}×`;
      trackedDiff?.refresh();
      annotations?.sync({origin: 'agent', runId: options.runId, parentRunId: options.parentRunId, silent: true});
      flash(ch);
      emitPending();
      return {html: currentHTML(), annotations: annotations?.snapshot()};
    },
    insertImage: (src, alt) => media.insertImage(src, alt),
    setOutline: (on) => media.setOutline(on),
    setFonts(docFont, uiFont) {
      const root = document.documentElement.style;
      if (docFont) root.setProperty('--doc-font', docFont);
      else root.removeProperty('--doc-font');
      if (uiFont) root.setProperty('--ui-font', uiFont);
      else root.removeProperty('--ui-font');
    },
    showFind: find.showFind,
    findNext: find.findNext,
    editLink: () => media.editLink(),
    refineFailed(cid) { const ch = byCid(cid); if (ch) ch.classList.remove('refining'); },
    highlightStep(step) {
      chgs().forEach((c) => c.classList.toggle('peek', step != null && c.dataset.step === String(step)));
    },
    revealStep(step) { const c = select({ step })[0]; if (c) { c.scrollIntoView({ block: 'center', behavior: 'smooth' }); flash(c); } },
    preview,
    endPreview,
    setThreads: (list) => threads.setThreads(list),
    openThread: (id) => threads.openThreadId(id),
    setAnnotationRuns: (runs) => annotations?.setRuns(runs),
  };

  normalize();
  if (window.MarginsAnnotationEngine) {
    annotations = new window.MarginsAnnotationEngine(doc, {getRevisionHTML: currentHTML, onChange: state => post('annotations', {html: currentHTML(), annotations: state})});
    window.MarginsAnnotations = annotations;
    window.editorGetAnnotationState = () => annotations.snapshot();
    window.editorGetSnapshot = () => window.margins.snapshot();
    window.editorShowAnnotationIntent = runId => {
      const run = annotations.state.runs.find(value => value.id === runId || value.runId === runId);
      if (run) post('showIntent', {intentId: run.intentId, step: run.step});
    };
    window.editorAskAboutAnnotation = value => {
      const id = typeof value === 'string' ? value : value?.id;
      const comment = annotations.state.comments.find(item => item.id === id);
      if (!comment || comment.anchor?.detached || doc.classList.contains('ro')) return false;
      const ranges = annotations.rangesForAnchor(comment.anchor), range = ranges[0];
      if (!range) return false;
      const focus = [...new Set([comment.anchor.start.blockId, comment.anchor.end.blockId])];
      threads.startThread({range, quote: comment.anchor.quote, focus, anchor: focus[0]});
      if (typeof value === 'object' && value.instruction) threads.sendThread(value.instruction);
      return true;
    };
  }
  post('ready');
})();
