// Margins editor: a contenteditable document with block-level tracked changes.
// Swift drives it through window.margins.*; it reports back via webkit.messageHandlers.margins.
(() => {
  'use strict';
  const $ = (s) => document.querySelector(s);
  const doc = $('#doc');
  const pop = $('#pop');
  const popin = $('#popin');
  const trackedDiff = window.MarginsTrackedDiff?.create(doc);
  const liveApps = window.MarginsLiveApps; // app markup enters parked; normalize() mounts it
  let annotations = null;
  let nativeSession = null;

  const post = (type, data = {}) => {
    if (document.body.classList.contains('semantic-zoom') && ['edited', 'reviewed', 'annotations'].includes(type)) return;
    const msg = Object.assign({ type }, data);
    if (nativeSession) msg.documentSession = nativeSession;
    if (annotations && ['edited', 'reviewed'].includes(type)) msg.annotations = annotations.snapshot();
    const h = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.margins;
    if (h) h.postMessage(msg);
    else (window.__marginsLog = window.__marginsLog || []).push(msg); // standalone/debug
  };

  document.execCommand('defaultParagraphSeparator', false, 'p');

  // ---------- ids ----------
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

  // Transient run state stays outside document HTML and supports concurrent prompts.
  const paragraphRuns = new Map();
  function drawParagraphRuns() {
    const active = new Set(paragraphRuns.values());
    // A replacement may move the highlighted paragraph into its original <del>.
    doc.querySelectorAll('.paragraph-working').forEach(el => { el.classList.remove('paragraph-working'); if (!el.className) el.removeAttribute('class'); });
    tops().forEach(el => {
      el.classList.toggle('paragraph-working',
        !doc.classList.contains('ro') && active.has(el.dataset.bid));
      if (el.getAttribute('class') === '') el.removeAttribute('class');
    });
    runProgress?.refresh();
  }

  let previewState = null;
  let links = null, threads = null, findKeys = null, folding = null, runProgress = null;
  const domHelpers = window.MarginsEditorParts.initDom({
    doc, trackedDiff,
    getAnnotations: () => annotations,
    getPreviewState: () => previewState,
    getFolding: () => folding,
    newBid, isChg, tops, chgs, byBid, insOf, delOf, drawParagraphRuns,
    tools: () => tools(),
  });
  const {
    SAFE_IMG, keepAttr, sanitize, squash, syncChecklists, blocksFrom, clean,
    blockHTML, blockState, editConflict, normalize, currentHTML, sectionOf,
  } = domHelpers;

  // ---------- tracked changes ----------
  function tools() {
    const t = document.createElement('span');
    t.className = 'tools';
    t.contentEditable = 'false';
    t.innerHTML = '<button class="ok" data-a="ok" title="Accept (A)">✓</button>' +
      '<button class="no" data-a="no" title="Reject (R)">✕</button>' +
      '<button class="chat" data-a="chat" title="Refine this change (C)">💬</button>';
    return t;
  }

  function makeChg(step, kind, delHTML, insHTML, bid) {
    const ch = document.createElement('div');
    ch.className = 'chg';
    ch.dataset.cid = newCid();
    ch.dataset.step = String(step);
    ch.dataset.bid = bid || newBid();
    ch.dataset.kind = kind;
    const del = document.createElement('del'); del.contentEditable = 'false'; liveApps.setHTML(del, delHTML);
    const ins = document.createElement('ins'); liveApps.setHTML(ins, insHTML);
    ch.append(del, ins, tools());
    return ch;
  }

  function flash(el) { el.classList.remove('flash'); void el.offsetWidth; el.classList.add('flash'); setTimeout(() => el.classList.remove('flash'), 1500); }

  function applyInsertAfterEdit(e, step, direct, lastAfter, missing, touched) {
    const html = sanitize(e.html || '');
    const key = e.blockId || '^';
    let anchor = lastAfter[key] || (key === '^' ? null : byBid(key));
    if (key !== '^' && !anchor) { missing.push(key); anchor = doc.lastElementChild; }
    if (!html) return;
    const nodes = direct ? blocksFrom(html) : [makeChg(step, 'insert', '', html)];
    const ref = anchor ? anchor.nextSibling : doc.firstChild;
    nodes.forEach((n) => doc.insertBefore(n, ref));
    lastAfter[key] = nodes[nodes.length - 1];
    touched.push(...nodes);
  }

  function applyReplaceEdit(el, html, step, direct, touched) {
    if (squash(blockHTML(el)) === squash(html)) return; // no-op edit
    if (direct) {
      const nodes = blocksFrom(html);
      if (nodes[0] && nodes[0].nodeType === 1) nodes[0].dataset.bid = el.dataset.bid;
      el.replaceWith(...nodes); touched.push(...nodes);
    } else if (isChg(el)) {
      liveApps.setHTML(insOf(el), html);
      el.dataset.step = String(step);
      el.dataset.kind = delOf(el).innerHTML.trim() ? 'replace' : 'insert';
      touched.push(el);
    } else {
      const ch = makeChg(step, 'replace', liveApps.outerHTML(el), html, el.dataset.bid);
      el.replaceWith(ch); touched.push(ch);
    }
  }

  function applyDeleteEdit(el, step, direct, touched) {
    if (direct) { annotations?.detachBlock(el.dataset.bid); el.remove(); }
    else if (isChg(el)) {
      if (!delOf(el).innerHTML.trim()) el.remove();
      else { insOf(el).innerHTML = ''; el.dataset.kind = 'delete'; el.dataset.step = String(step); touched.push(el); }
    } else {
      const ch = makeChg(step, 'delete', liveApps.outerHTML(el), '', el.dataset.bid);
      el.replaceWith(ch); touched.push(ch);
    }
  }

  function isEditingOutsideTargets(targets) {
    const selection = getSelection();
    return document.activeElement === doc && selection?.rangeCount && doc.contains(selection.anchorNode) &&
      targets.every(id => { const el = byBid(id); return !el || !selection.getRangeAt(0).intersectsNode(el); });
  }

  function applyEdits(step, edits, direct, options = {}) {
    normalize();
    annotations?.sync({silent: true});
    // Validate the complete plan before mutating anything. A conflict in one
    // target must not leave the other operations partly applied.
    const targets = (edits || []).filter(e => !(e.op === 'insertAfter' && (!e.blockId || e.blockId === '^'))).map(e => e.blockId);
    const conflict = edits?.length ? editConflict(options, targets, direct) : null;
    if (conflict) return conflict;
    const editingElsewhere = isEditingOutsideTargets(targets);
    const missing = [], touched = [], lastAfter = {};
    for (const e of edits || []) {
      if (e.op === 'insertAfter') { applyInsertAfterEdit(e, step, direct, lastAfter, missing, touched); continue; }
      const el = byBid(e.blockId);
      if (!el) { missing.push(e.blockId); continue; }
      const html = sanitize(e.html || '');
      if (e.op === 'replace') applyReplaceEdit(el, html, step, direct, touched);
      else if (e.op === 'delete') applyDeleteEdit(el, step, direct, touched);
    }
    normalize();
    annotations?.sync({origin: 'agent', runId: options.runId, parentRunId: options.parentRunId, silent: true});
    const els = touched.filter((n) => n.nodeType === 1 && n.isConnected);
    els.forEach(flash);
    if (els[0]) {
      folding?.reveal(els[0]);
      if (!editingElsewhere) els[0].scrollIntoView({ block: 'center', behavior: 'smooth' });
    }
    emitPending();
    return { html: currentHTML(), annotations: annotations?.snapshot(), missing, changes: els.filter(isChg).length };
  }

  // ---------- review ----------
  let rev = { ok: 0, no: 0, secs: new Set() }, revTimer = null;
  function noteReview(ch, ok) {
    rev[ok ? 'ok' : 'no']++;
    rev.secs.add(sectionOf(ch));
    syncEditDirty();
    clearTimeout(revTimer);
    revTimer = setTimeout(flushReview, 700);
  }
  function flushReview() {
    clearTimeout(revTimer);
    if (!rev.ok && !rev.no) { syncEditDirty(); return; }
    post('reviewed', { accepted: rev.ok, rejected: rev.no, sections: [...rev.secs], html: currentHTML() });
    rev = { ok: 0, no: 0, secs: new Set() };
    syncEditDirty();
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
    window.MarginsTheme?.settle(nodes, ok);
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
    if (doc.classList.contains('ro')) return {count: 0, ...previewState.savedSnapshot()};
    const list = select(filter);
    list.forEach((c) => resolve(c, ok));
    findKeys?.resetCur();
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
    document.body.classList.toggle('has-pending', all.length > 0);
    $('#selbar').classList.toggle('on', selected > 0);
    $('#selcount').textContent = `${selected} selected`;
    post('pending', { total: all.length, byStep, selected });
    threads?.scheduleOutline();
    threads?.scheduleMarks();
  }

  // ---------- inline edits ----------
  let editSecs = new Set(), editTimer = null, editDirty = false;
  const setEditDirty = (dirty) => { if (editDirty !== dirty) { editDirty = dirty; post('dirty', { dirty }); } };
  const syncEditDirty = () => setEditDirty(editSecs.size > 0 || rev.ok > 0 || rev.no > 0);
  const state = {annotationInput: null, annotationPaste: null};
  function prepareTypingParagraph() {
    // Give the first native edit a stable parent before WebKit records its undo.
    // By beforeinput, WebKit has already chosen its target range.
    const nativeSelection = getSelection();
    if (!doc.firstChild && !doc.classList.contains('ro') && nativeSelection?.isCollapsed && nativeSelection.anchorNode === doc) {
      const p = document.createElement('p'); p.append(document.createElement('br')); doc.append(p);
      nativeSelection.setPosition(p, 0);
      normalize();
    }
  }
  doc.addEventListener('compositionstart', prepareTypingParagraph);
  function singleParentRunId(priorState, selection, caret) {
    const spans = priorState?.spans || [];
    const matching = spans.filter(span => selection
      ? span.start < selection.end && span.end > selection.start
      : span.start < caret && span.end > caret);
    const parentRuns = new Set(matching.map(span => span.runId || span.parentRunId).filter(Boolean));
    return parentRuns.size === 1 ? [...parentRuns][0] : undefined;
  }
  function buildAnnotationRange(selection, caret, priorState) {
    if (caret == null) return null;
    const start = selection ? selection.start : caret;
    const end = selection ? selection.end : caret;
    return {start, end, length: priorState.text.length};
  }
  function captureAnnotationInput(e) {
    annotations?.sync({silent: true});
    const inputType = e.inputType || '';
    const selection = annotations?.selectionFromDOM(), caret = annotations?.getCaretOffset();
    const priorState = annotations?.getState();
    if (/^delete/.test(inputType) && selection) annotations.detachDeleted(selection.start, selection.end);
    const range = buildAnnotationRange(selection, caret, priorState);
    const history = inputType === 'historyUndo' ? 'undo' : inputType === 'historyRedo' ? 'redo' : null;
    state.annotationInput = {
      history,
      origin: state.annotationPaste || /insertFrom(Paste|Drop)/.test(inputType) ? 'pasted' : 'author',
      inputType,
      edit: /^(insert|delete)/.test(inputType) && range ? Object.assign({}, range, {priorSpans: priorState.spans, priorComments: priorState.comments}) : null,
      parentRunId: singleParentRunId(priorState, selection, caret),
      insertion: /^insert/.test(inputType) && !/^insertLink/.test(inputType) ? range : null,
    };
  }
  doc.addEventListener('beforeinput', captureAnnotationInput);
  function noteEdit(node) {
    if (!node) { const s = getSelection(); node = s && s.anchorNode; }
    editSecs.add(sectionOf(node));
    syncEditDirty();
    clearTimeout(editTimer);
    editTimer = setTimeout(flushEdits, 1500);
  }
  function uncheckNewListItem() {
    const node = getSelection().anchorNode;
    const el = node && (node.nodeType === 1 ? node : node.parentElement);
    const box = el && el.closest('li')?.querySelector(':scope > input[type=checkbox]');
    if (box) { box.checked = false; box.removeAttribute('checked'); }
  }
  function applyAnnotationInputEdit(synced) {
    const edit = state.annotationInput.edit, delta = annotations.getState().text.length - edit.length;
    if (/^delete/.test(state.annotationInput.inputType) && edit.start === edit.end && delta < 0) {
      if (/Backward/.test(state.annotationInput.inputType)) edit.start = Math.max(0, edit.start + delta);
      else edit.end = edit.end - delta;
    }
    const length = Math.max(0, delta + edit.end - edit.start);
    const removed = edit.priorComments
      .filter(comment => !comment.detached && comment.start >= edit.start && comment.end <= edit.end && comment.end > comment.start)
      .map(comment => ({id: comment.id, quote: comment.anchor.quote}));
    annotations.reconcileReplacement(edit.start, edit.start + length, removed);
    annotations.applyExactEdit(edit.priorSpans, {
      start: edit.start, end: edit.end, insertedLength: length,
      origin: state.annotationInput.origin, parentRunId: state.annotationInput.parentRunId, advanceRevision: !synced
    });
  }
  function applyAnnotationPaste(synced) {
    const current = annotations.getState().text;
    const start = state.annotationPaste.kind === 'drop' && state.annotationInput?.insertion ? state.annotationInput.insertion.start : state.annotationPaste.start;
    // The paste caret is collapsed; its global offset is measured from the
    // common unchanged suffix, preserving formatting and multi-block copies.
    let suffix = 0;
    while (suffix < state.annotationPaste.after.length && suffix < current.length - start &&
      state.annotationPaste.after[state.annotationPaste.after.length - suffix - 1] === current[current.length - suffix - 1]) suffix++;
    const end = current.length - suffix;
    if (state.annotationPaste.payload) annotations.applyClipboard(state.annotationPaste.payload, start, end);
    else if (!state.annotationInput?.insertion) annotations.markOrigin(start, end, 'pasted', !synced);
    state.annotationPaste = null;
  }
  doc.addEventListener('input', (e) => {
    syncChecklists();
    if (e.inputType === 'insertParagraph') uncheckNewListItem();
    normalize();
    const synced = annotations?.sync(Object.assign({silent: true}, state.annotationInput || {}));
    if (state.annotationInput?.edit && annotations) applyAnnotationInputEdit(synced);
    if (state.annotationPaste && annotations && (state.annotationPaste.kind !== 'drop' || e.inputType === 'insertFromDrop')) {
      applyAnnotationPaste(synced);
    }
    state.annotationInput = null;
    noteEdit(); links.syncLinkPop(); threads.scheduleOutline();
  });
  function flushEdits() {
    clearTimeout(editTimer);
    if (!editSecs.size) { syncEditDirty(); return; }
    const sections = [...editSecs];
    editSecs = new Set();
    normalize();
    annotations?.sync({silent: true});
    post('edited', { sections, html: currentHTML() });
    syncEditDirty();
    emitPending();
  }

  // ---------- author formatting ----------
  const formatbar = $('#formatbar');
  const formatting = window.MarginsFormatting.create({
    doc, formatbar, trackedDiff, syncChecklists, prepareTypingParagraph, noteEdit, normalize,
    scheduleOutline: () => threads.scheduleOutline(),
  });
  const format = command => formatting.format(command);
  links = window.MarginsEditorParts.initLinksMedia({
    $, doc, post, SAFE_IMG, keepAttr, trackedDiff, normalize, noteEdit, state,
    getAnnotations: () => annotations, captureAnnotationInput,
  });
  threads = window.MarginsEditorParts.initThreadsOutline({
    $, doc, post, tops, isChg, insOf, clean, byBid, flash, hideLinkPop: () => links.hideLinkPop(), closeRefine: () => findKeys?.closeRefine(), getFolding: () => folding,
  });
  folding = window.MarginsFolding?.create({
    doc, scroller: threads.scroller, foldmarks: $('#foldmarks'), tops, byBid, flash,
    onLayoutChange: () => { threads.scheduleMarks(); findKeys?.scheduleFind(); },
  });
  findKeys = window.MarginsEditorParts.initFindAndKeys({
    $, doc, pop, popin, post, scroller: threads.scroller, lurl: links.lurl, tin: threads.tin,
    chgs, normalize, resolve, resolveWhere, emitPending, flushEdits,
    openURL: links.openURL, editLink: links.editLink,
    selInfo: threads.selInfo, startThread: threads.startThread, closeThread: threads.closeThread, threads, getFolding: () => folding,
  });
  previewState = window.MarginsSemanticZoom.create({
    doc, post, currentHTML, annotationEngine: () => annotations,
    flush: () => { flushEdits(); flushReview(); },
    dismiss: () => { findKeys.closeRefine(); threads.closeThread(); threads.hideChip(); links.hideLinkPop(); },
    refresh: () => { liveApps.mountAll(); trackedDiff?.refresh(); threads.buildOutline(); threads.drawMarks(); },
    restore: () => { normalize(); emitPending(); },
  });
  const conflicts = window.MarginsConflicts?.create({ doc, post, sanitize, blocksFrom, normalize, currentHTML, getAnnotations: () => annotations });
  runProgress = window.MarginsEditorParts.initRunProgress?.({ $, doc, post, paragraphRuns, scroller: threads.scroller });
  const {preview, endPreview} = previewState;

  // ---------- API for Swift ----------
  window.margins = {
    format,
    load(html, annotationState, session) {
      if (session != null) nativeSession = session;
      // Native flushes the outgoing document before switching. A load is a new
      // document boundary: a delayed event from the old DOM must never save it.
      clearTimeout(editTimer); editSecs = new Set(); editDirty = false;
      clearTimeout(revTimer); rev = {ok: 0, no: 0, secs: new Set()};
      state.annotationInput = null; state.annotationPaste = null;
      previewState.reset(); folding?.reset(); paragraphRuns.clear(); runProgress?.reset(); formatting.reset(); threads.closeThread();
      doc.replaceChildren(liveApps.fragment(html)); doc.contentEditable = 'true'; doc.classList.remove('ro');
      document.body.classList.remove('previewing');
      bumpSeq(); normalize(); annotations?.load(annotationState); emitPending();
      return currentHTML();
    },
    setParagraphWorking(step, blockId) {
      if (blockId) paragraphRuns.set(step, blockId); else paragraphRuns.delete(step);
      drawParagraphRuns();
    },
    flushForSave: () => { flushEdits(); flushReview(); },
    snapshot: () => { flushEdits(); if (previewState.savedSnapshot()) return previewState.savedSnapshot(); annotations?.sync({silent: true}); return {html: currentHTML(), annotations: annotations?.snapshot()}; },
    html: () => { flushEdits(); return previewState.savedSnapshot()?.html ?? currentHTML(); },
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
      liveApps.setHTML(insOf(ch), h);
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
    insertImage: (src, alt) => links.insertImage(src, alt),
    setOutline: (on) => threads.setOutline(on),
    setCloudMode: (on) => threads.setCloudMode(on),
    setTheme: (theme) => window.MarginsTheme?.apply(theme),
    setZenMode: (options) => window.MarginsZen?.set(options),
    setFonts(docFont, uiFont) {
      const root = document.documentElement.style;
      if (docFont) root.setProperty('--doc-font', docFont); else root.removeProperty('--doc-font');
      if (uiFont) root.setProperty('--ui-font', uiFont); else root.removeProperty('--ui-font');
    },
    showFind: (...a) => findKeys.showFind(...a), findNext: (...a) => findKeys.findNext(...a), editLink: () => links.editLink(),
    refineFailed(cid) { const ch = byCid(cid); if (ch) ch.classList.remove('refining'); },
    highlightStep: (step) => chgs().forEach((c) => c.classList.toggle('peek', step != null && c.dataset.step === String(step))),
    revealStep(step) { const c = select({ step })[0]; if (c) { folding?.reveal(c); c.scrollIntoView({ block: 'center', behavior: 'smooth' }); flash(c); } },
    preview, endPreview,
    setSemanticZoomLoading: previewState.setSemanticZoomLoading,
    setSemanticZoom: previewState.setSemanticZoom,
    clearSemanticZoom: previewState.clearSemanticZoom,
    visibleAnchorHeading: previewState.visibleAnchorHeading,
    liveWordCount: previewState.liveWordCount,
    setThreads: (list) => threads.setThreads(list), openThread: (id) => threads.openThreadId(id), showAgentRuns: () => window.MarginsAnnotationUI?.showAgentRuns?.(),
    selectedText: () => getSelection()?.toString() || '',
    startThreadFromSelection: () => { const info = threads.selInfo(); if (info) threads.startThread(info); },
    submitCurrentParagraph: () => findKeys.submitCurrentParagraph(),
    setAnnotationRuns: (runs) => annotations?.setRuns(runs),
  };
  Object.assign(window.margins, conflicts?.api, folding?.api, runProgress?.api);

  normalize();
  if (window.MarginsAnnotationEngine) {
    annotations = new window.MarginsAnnotationEngine(doc, {getRevisionHTML: currentHTML, onChange: s => post('annotations', {html: currentHTML(), annotations: s})});
    window.MarginsAnnotations = annotations;
    window.editorGetAnnotationState = () => previewState.savedSnapshot()?.annotations || annotations.snapshot();
    window.editorGetSnapshot = () => window.margins.snapshot();
    window.editorShowAnnotationIntent = runId => {
      const run = annotations.state.runs.find(v => v.id === runId || v.runId === runId);
      if (run) post('showIntent', {intentId: run.intentId, step: run.step});
    };
    window.editorAskAboutAnnotation = value => threads.askAboutAnnotation(value, annotations);
  }
  post('ready');
})();
