// Outline rail and inline selection discussion threads for Margins editor.
(() => {
  'use strict';
  const parts = (window.MarginsEditorParts = window.MarginsEditorParts || {});
  const $ = (s) => document.querySelector(s);
  const doc = $('#doc');
  let post, tops, isChg, insOf, clean, byBid, flash, hideLinkPop, closeRefine, getFolding;
  // ---------- outline ----------
  // A rail beside the page when there's room, otherwise a strip of ticks on the right edge that expands on hover.
  const outline = $('#outline'), otoc = $('#otoc'), oticks = $('#oticks'), scroller = $('#scroll');
  let outlineOn = true, outlineTimer = null, heads = [];
  const RAIL_MIN_WIDTH = 940;
  function scheduleOutline() { clearTimeout(outlineTimer); outlineTimer = setTimeout(buildOutline, 120); }
  function outlineHeads() {
    // Live headings plus headings the agent is proposing (inside <ins>); deleted ones are skipped.
    const out = [];
    let cur = null;
    tops().forEach((el) => {
      const hs = /^H[1-3]$/.test(el.tagName) ? [el] : isChg(el) ? [...(insOf(el) || el).querySelectorAll('h1,h2,h3')].filter(h => !h.closest('figure[data-app]')) : [];
      hs.forEach((h) => { cur = { el: h, level: +h.tagName[1], text: clean(h).textContent.trim(), proposed: isChg(el), ins: false, del: false }; out.push(cur); });
      if (isChg(el) && cur) { if (el.dataset.kind === 'delete') cur.del = true; else cur.ins = true; }
    });
    return out.filter((h) => h.text);
  }
  function buildOutline() {
    heads = outlineHeads();
    const show = outlineOn && heads.length >= 2;
    document.body.classList.toggle('has-outline', show);
    if (!show) return;
    const minLevel = Math.min(...heads.map((h) => h.level));
    otoc.innerHTML = ''; oticks.innerHTML = '';
    heads.forEach((h, i) => {
      const depth = h.level - minLevel;
      const a = document.createElement('a');
      a.className = 'd' + depth + (h.proposed ? ' prop' : '');
      a.dataset.i = i;
      a.title = h.text;
      const t = document.createElement('span'); t.className = 't'; t.textContent = h.text; a.appendChild(t);
      if (h.ins || h.del) { const d = document.createElement('span'); d.className = 'pd' + (h.ins ? '' : ' del'); d.title = 'Pending changes'; a.appendChild(d); }
      a.addEventListener('mousedown', (e) => e.preventDefault());
      a.addEventListener('click', () => goHead(i));
      otoc.appendChild(a);
      const k = document.createElement('i');
      k.className = 'd' + Math.min(depth, 2) + (h.ins ? ' ins' : h.del ? ' del' : '');
      k.dataset.i = i;
      oticks.appendChild(k);
    });
    layoutOutline();
    spyOutline();
  }
  function layoutOutline() {
    document.body.classList.toggle('outline-rail', innerWidth >= RAIL_MIN_WIDTH);
    outline.style.top = scroller.getBoundingClientRect().top + 'px';
  }
  function goHead(i) {
    const h = heads[i]; if (!h) return;
    getFolding?.()?.reveal(h.el);
    const top = h.el.getBoundingClientRect().top - scroller.getBoundingClientRect().top + scroller.scrollTop - 24;
    scroller.scrollTo({ top, behavior: 'smooth' });
    flash(h.el);
  }
  function spyOutline() {
    if (!document.body.classList.contains('has-outline')) return;
    const edge = scroller.getBoundingClientRect().top + 80;
    let cur = 0;
    heads.forEach((h, i) => { if (h.el.isConnected && h.el.getBoundingClientRect().top <= edge) cur = i; });
    outline.querySelectorAll('[data-i]').forEach((e) => e.classList.toggle('cur', +e.dataset.i === cur));
    const a = otoc.querySelector('a.cur');
    if (a && document.body.classList.contains('outline-rail')) {
      const r = a.getBoundingClientRect(), o = otoc.getBoundingClientRect();
      if (r.top < o.top || r.bottom > o.bottom) a.scrollIntoView({ block: 'nearest' });
    }
  }
  oticks.addEventListener('click', (e) => { const i = e.target.dataset && e.target.dataset.i; if (i != null) goHead(+i); });
  $('#ohide').addEventListener('click', () => { setOutline(false); post('outline', { visible: false }); });
  scroller.addEventListener('scroll', spyOutline, { passive: true });
  addEventListener('resize', () => { if (document.body.classList.contains('has-outline')) layoutOutline(); });
  // Both header rows can change height independently of the window size.
  const headerObserver = new ResizeObserver(layoutOutline);
  headerObserver.observe($('#bar'));
  headerObserver.observe($('#formatbar'));
  headerObserver.observe($('#findbar'));
  function setOutline(on) { outlineOn = !!on; buildOutline(); }

  // ---------- inline discussion threads ----------
  // Select text → "Ask" chip (or ⌘J) → a popover thread anchored to that passage. The agent answers
  // in the thread; any edits it makes land as ordinary tracked changes. Threads persist as 💬 markers.
  const chip = $('#askchip'), tpop = $('#tpop'), tquote = $('#tquote'), tmsgs = $('#tmsgs'), tchips = $('#tchips'),
    tin = $('#tin'), tmarks = $('#tmarks'), tcloud = $('#tcloud');
  let threads = [], openT = null, chipFor = null, chipTimer = null, marksTimer = null, cloudMode = false;
  const hasHL = !!(window.CSS && CSS.highlights && window.Highlight);
  const uuid = () => (crypto.randomUUID ? crypto.randomUUID()
    : 'xxxxxxxx-xxxx-4xxx-yxxx-xxxxxxxxxxxx'.replace(/[xy]/g, (c) => { const r = Math.random() * 16 | 0; return (c === 'x' ? r : (r & 3 | 8)).toString(16); }));
  const trunc = (s, n) => (s.length > n ? s.slice(0, n - 1).trimEnd() + '…' : s);
  const plain = (s) => (s || '').replace(/\s+/g, ' ').trim();
  const threadOpen = () => tpop.style.display === 'flex';

  function setHL(range) {
    if (!hasHL) return;
    if (range && !range.collapsed) CSS.highlights.set('thread', new Highlight(range)); else CSS.highlights.delete('thread');
  }

  function selInfo() {
    if (doc.classList.contains('ro')) return null;
    const s = getSelection();
    if (!s || !s.rangeCount || s.isCollapsed) return null;
    const r = s.getRangeAt(0);
    if (!doc.contains(r.commonAncestorContainer)) return null;
    const fragment = r.cloneContents();
    window.MarginsTrackedDiff?.strip(fragment);
    const quote = plain(fragment.textContent);
    if (quote.length < 2) return null;
    const focus = tops().filter((el) => el.dataset.bid && r.intersectsNode(el)).map((el) => el.dataset.bid);
    if (!focus.length) return null;
    return { range: r.cloneRange(), quote: quote.slice(0, 2000), focus, anchor: focus[0] };
  }

  // Re-find a thread's quote in its blocks (the original Range dies when blocks are rewritten).
  function findQuote(t) {
    const want = plain(t.quote);
    if (!want) return null;
    for (const id of [...new Set([t.anchor, ...(t.focus || [])])]) {
      const el = id && byBid(id);
      if (!el) continue;
      const map = [];
      let norm = '', prevSpace = true;
      const w = document.createTreeWalker(el, NodeFilter.SHOW_TEXT);
      for (let n; (n = w.nextNode());) {
        if (n.parentNode.closest && (n.parentNode.closest('.tools,.rb,.diff-removed') || !n.parentElement.getClientRects().length)) continue;
        const v = n.nodeValue;
        for (let i = 0; i < v.length; i++) {
          const sp = /\s/.test(v[i]);
          if (sp && prevSpace) continue;
          norm += sp ? ' ' : v[i];
          map.push([n, i]);
          prevSpace = sp;
        }
      }
      for (const q of [want, want.slice(0, 80).trim(), want.slice(0, 32).trim()]) {
        if (q.length < 2) continue;
        const k = norm.indexOf(q);
        if (k < 0) continue;
        const a = map[k], b = map[k + q.length - 1], r = document.createRange();
        r.setStart(a[0], a[1]);
        r.setEnd(b[0], b[1] + 1);
        return r;
      }
    }
    return null;
  }
  const rangeLive = (r) => r && !r.collapsed && doc.contains(r.startContainer) && doc.contains(r.endContainer);

  // ----- the "Ask" chip on selections -----
  function hideChip() { chip.style.display = 'none'; if ($('#commentchip')) $('#commentchip').style.display = 'none'; chipFor = null; }
  function syncChip() {
    clearTimeout(chipTimer);
    chipTimer = setTimeout(() => {
      const i = threadOpen() || ($('#annotation-card') && !$('#annotation-card').hidden) ? null : selInfo();
      if (!i) { hideChip(); return; }
      chipFor = i;
      const rects = i.range.getClientRects();
      const first = rects[0] || i.range.getBoundingClientRect();
      chip.style.display = 'flex';
      const above = first.top - chip.offsetHeight - 8;
      chip.style.top = (above > 46 ? above : first.bottom + 8) + 'px';
      chip.style.left = Math.max(10, Math.min(window.innerWidth - chip.offsetWidth - 10, first.left)) + 'px';
      const commentChip = $('#commentchip');
      if (commentChip) {
        commentChip.style.display = 'flex';
        commentChip.style.top = chip.style.top;
        commentChip.style.left = Math.min(window.innerWidth - commentChip.offsetWidth - 10, parseFloat(chip.style.left) + chip.offsetWidth + 5) + 'px';
      }
    }, 160);
  }
  document.addEventListener('selectionchange', () => { if (document.activeElement !== tin) syncChip(); });
  chip.addEventListener('mousedown', (e) => { e.preventDefault(); e.stopPropagation(); const i = chipFor || selInfo(); if (i) startThread(i); });
  window.editorAskAboutSelection = () => { const info = chipFor || selInfo(); if (info) startThread(info); };

  // ----- the popover -----
  function startThread(i) {
    hideChip();
    hideLinkPop();
    closeRefine();
    openT = { id: uuid(), quote: i.quote, focus: i.focus, anchor: i.anchor, range: i.range };
    getSelection().removeAllRanges();
    showThread();
  }
  function openThreadId(id) {
    const th = threads.find((x) => x.id === id);
    if (!th || doc.classList.contains('ro')) return;
    hideChip();
    openT = { id: th.id, quote: th.quote, focus: th.focus || [], anchor: th.anchor, range: null };
    openT.range = findQuote(openT);
    const el = (openT.range && openT.range.startContainer.parentElement) || byBid(th.anchor);
    if (el) {
      getFolding?.()?.reveal(el);
      el.scrollIntoView({ block: 'center' });
    }
    showThread();
  }
  function showThread() {
    tquote.textContent = '“' + trunc(openT.quote, 220) + '”';
    tquote.title = openT.quote;
    tin.value = '';
    renderThread();
    placeThread();
    setHL(openT.range);
    drawMarks();
    tin.focus();
  }
  function closeThread() {
    if (!openT) return;
    openT = null;
    tpop.style.display = 'none';
    setHL(null);
    drawMarks();
  }
  function placeThread() {
    if (!openT) return;
    tpop.style.display = 'flex';
    let rect = rangeLive(openT.range) ? openT.range.getBoundingClientRect() : null;
    if (!rect || (!rect.width && !rect.height)) { const b = byBid(openT.anchor); rect = b ? b.getBoundingClientRect() : null; }
    if (!rect) rect = { top: 80, bottom: 80, left: 80, right: 80 };
    const W = tpop.offsetWidth, H = tpop.offsetHeight, art = doc.getBoundingClientRect();
    let left, top;
    if (window.innerWidth - art.right >= W + 20) { left = art.right + 12; top = rect.top - 10; }
    else {
      // Below (or above) the whole passage block so its tracked changes stay visible; else hug the quote.
      const blk = byBid(openT.anchor), br = blk ? blk.getBoundingClientRect() : rect;
      left = Math.max(10, Math.min(window.innerWidth - W - 10, rect.left));
      if (br.bottom + 8 + H <= window.innerHeight - 10) top = br.bottom + 8;
      else if (br.top - H - 8 >= 46) top = br.top - H - 8;
      else {
        top = rect.bottom + 8;
        if (top + H > window.innerHeight - 10 && rect.top - H - 8 > 46) top = rect.top - H - 8;
      }
    }
    tpop.style.left = left + 'px';
    tpop.style.top = Math.max(46, Math.min(window.innerHeight - H - 10, top)) + 'px';
  }
  function bubble(cls, text) {
    const d = document.createElement('div');
    d.className = 'tm ' + cls;
    if (text) d.textContent = text;
    tmsgs.appendChild(d);
    return d;
  }
  function renderWorkingMessage(m) {
    const a = bubble('ai working');
    a.innerHTML = '<span class="spin"></span><span class="act"></span>';
    a.querySelector('.act').textContent = m.waiting ? 'Waiting for your permission — see the banner above' : (m.activity || 'Thinking…');
    if (m.step && !m.cloud) {
      const b = document.createElement('button');
      b.className = 'stop'; b.textContent = 'Stop';
      b.addEventListener('click', () => post('stop', { step: m.step }));
      a.appendChild(b);
    }
  }
  function appendMessageExtras(a, m) {
    const files = m.files || [];
    if (files.length) {
      const f = document.createElement('span');
      f.className = 'files';
      f.textContent = `Changed ${files.length} file${files.length > 1 ? 's' : ''}: ${files.slice(0, 4).join(', ')}${files.length > 4 ? ', …' : ''}`;
      f.title = files.join('\n');
      a.appendChild(f);
    }
    (m.notes || []).forEach((n) => { const s = document.createElement('span'); s.className = 'sum'; s.textContent = n; a.appendChild(s); });
  }
  function renderResolvedMessage(m) {
    const a = bubble('ai', m.reply || '');
    if (m.status === 'pending' || m.status === 'reviewed') {
      if (m.summary && !m.reply) { const s = document.createElement('span'); s.className = 'sum'; s.textContent = m.summary; a.appendChild(s); }
      const c = document.createElement('span');
      if (m.changes > 0) {
        c.className = 'chgs';
        c.textContent = `Proposed ${m.changes} change${m.changes > 1 ? 's' : ''} · Review ↓`;
        c.addEventListener('click', () => { window.margins.revealStep(m.step); });
      } else { c.className = 'chgs done'; c.textContent = 'Changes reviewed'; }
      a.appendChild(c);
    } else if (!m.reply && !(m.files || []).length) {
      a.textContent = m.summary || 'No changes needed.';
    }
    appendMessageExtras(a, m);
  }
  function renderThread() {
    if (!openT) return;
    const th = threads.find((x) => x.id === openT.id);
    const msgs = th ? th.messages : [];
    tmsgs.innerHTML = '';
    tchips.style.display = msgs.length ? 'none' : 'flex';
    let working = false;
    for (const m of msgs) {
      bubble('me', m.text);
      if (m.status === 'working') { working = true; renderWorkingMessage(m); continue; }
      if (m.status === 'failed') { bubble('ai err', m.error || 'Something went wrong.'); continue; }
      renderResolvedMessage(m);
    }
    tin.disabled = working;
    tin.placeholder = threadPlaceholder(working, msgs.length > 0);
    tmsgs.scrollTop = tmsgs.scrollHeight;
  }
  function threadPlaceholder(working, replying) {
    if (working) return 'Working…';
    if (cloudMode) return 'Task for the cloud agent…';
    return replying ? 'Reply…' : 'Ask about this, or say how to change it…';
  }
  function notifyThreadsChanged() {
    document.dispatchEvent(new CustomEvent('margins-threads-changed', { detail: { threads } }));
  }
  function sendToThread(id, text) {
    text = (text || '').trim();
    const t = threads.find((x) => x.id === id);
    if (!t || !text || t.messages.some((m) => m.status === 'working')) return false;
    post('ask', { thread: t.id, quote: t.quote || '', focus: t.focus || [], anchor: t.anchor || '', message: text });
    t.messages.push({ text, status: 'working', activity: 'Starting…' });
    if (openT && openT.id === id) { renderThread(); placeThread(); }
    drawMarks();
    notifyThreadsChanged();
    return true;
  }
  function sendThread(text) {
    text = (text || '').trim();
    if (!openT || !text || tin.disabled) return;
    const t = openT;
    post('ask', { thread: t.id, quote: t.quote, focus: t.focus, anchor: t.anchor, message: text });
    let th = threads.find((x) => x.id === t.id);
    if (!th) { th = { id: t.id, anchor: t.anchor, focus: t.focus, quote: t.quote, messages: [] }; threads.push(th); }
    th.messages.push({ text, status: 'working', activity: 'Starting…' });
    tin.value = '';
    autosize();
    renderThread();
    placeThread();
    drawMarks();
    notifyThreadsChanged();
  }
  // Mirrors the main composer's Local/Cloud setting in the thread popover.
  function setCloudMode(on) {
    cloudMode = !!on;
    tcloud.hidden = !cloudMode;
    renderThread();
  }
  function autosize() { tin.style.height = 'auto'; tin.style.height = Math.min(120, tin.scrollHeight + 2) + 'px'; }
  tin.addEventListener('input', autosize);
  tin.addEventListener('keydown', (e) => {
    if (e.key === 'Enter' && !e.shiftKey && !e.isComposing) { e.preventDefault(); sendThread(tin.value); }
    else if (e.key === 'Escape') { e.preventDefault(); closeThread(); }
  });
  tchips.querySelectorAll('[data-q]').forEach((b) => b.addEventListener('click', () => sendThread(b.dataset.q)));
  $('#tclose').addEventListener('click', closeThread);
  document.addEventListener('mousedown', (e) => {
    if (openT && !tpop.contains(e.target) && !e.target.closest('.tmark') && !e.target.closest('.tools')) closeThread();
  });

  // ----- margin markers -----
  const BUBBLE = '<svg class="bubsvg" viewBox="0 0 20 18" aria-hidden="true"><path d="M10 1.5C5.03 1.5 1.5 4.6 1.5 8.3c0 2.1 1.1 3.9 2.9 5.1-.2 1.3-.9 2.4-1.9 3.1 2.1 0 3.8-.8 4.9-1.9.8.2 1.7.3 2.6.3 4.97 0 8.5-3.1 8.5-6.8S14.97 1.5 10 1.5z"/></svg>';
  function scheduleMarks() { clearTimeout(marksTimer); marksTimer = setTimeout(drawMarks, 80); }
  function drawMarks() {
    tmarks.innerHTML = '';
    if (doc.classList.contains('ro')) return;
    const sr = scroller.getBoundingClientRect(), ar = doc.getBoundingClientRect();
    const stack = new Map();
    for (const t of threads) {
      const el = [t.anchor, ...(t.focus || [])].map((id) => id && byBid(id)).find(Boolean);
      if (!el || el.classList.contains('folded-hidden')) continue;
      const n = stack.get(el) || 0;
      stack.set(el, n + 1);
      const r = el.getBoundingClientRect();
      const m = document.createElement('button');
      const busy = t.messages.some((x) => x.status === 'working');
      m.className = 'tmark' + (openT && openT.id === t.id ? ' on' : '') + (busy ? ' busy' : '');
      m.innerHTML = BUBBLE + (t.messages.length > 1 ? `<span class="n">${t.messages.length}</span>` : '');
      m.title = `“${trunc(t.quote, 120)}” — ${t.messages.length} message${t.messages.length === 1 ? '' : 's'}`;
      m.style.top = (r.top - sr.top + scroller.scrollTop + 2 + n * 24) + 'px';
      m.style.left = (ar.left - sr.left + scroller.scrollLeft + 10) + 'px';
      m.addEventListener('mousedown', (e) => {
        e.preventDefault(); e.stopPropagation();
        if (openT && openT.id === t.id) closeThread(); else openThreadId(t.id);
      });
      tmarks.appendChild(m);
    }
  }
  new ResizeObserver(scheduleMarks).observe(doc);
  window.addEventListener('resize', () => { scheduleMarks(); placeThread(); hideChip(); });
  scroller.addEventListener('scroll', () => { if (openT) placeThread(); if (chipFor) syncChip(); }, { passive: true });
  doc.addEventListener('input', scheduleMarks);

  function setThreads(list) {
    threads = Array.isArray(list) ? list : [];
    if (openT) {
      const th = threads.find((x) => x.id === openT.id);
      if (th && th.focus && th.focus.length) openT.focus = th.focus;
      if (!rangeLive(openT.range)) { openT.range = findQuote(openT); setHL(openT.range); }
      renderThread();
      placeThread();
    }
    drawMarks();
    notifyThreadsChanged();
  }

  function askAboutAnnotation(value, annotations) {
    const id = typeof value === 'string' ? value : value?.id;
    const comment = annotations.state.comments.find((item) => item.id === id);
    if (!comment || comment.anchor?.detached || doc.classList.contains('ro')) return false;
    const ranges = annotations.rangesForAnchor(comment.anchor), range = ranges[0];
    if (!range) return false;
    const focus = [...new Set([comment.anchor.start.blockId, comment.anchor.end.blockId])];
    startThread({range, quote: comment.anchor.quote, focus, anchor: focus[0]});
    if (typeof value === 'object' && value.instruction) sendThread(value.instruction);
    return true;
  }

  parts.initThreadsOutline = (ctx) => {
    ({post, tops, isChg, insOf, clean, byBid, flash, hideLinkPop, closeRefine, getFolding} = ctx);
    window.MarginsAgentThreads = {
      getThreads: () => threads,
      openThread: (id) => openThreadId(id),
      sendToThread,
      stopStep: (step) => post('stop', { step }),
      openURL: (url) => post('openURL', { url }),
      focusBlock: (thread) => {
        const el = [thread?.anchor, ...(thread?.focus || [])].map((id) => id && byBid(id)).find(Boolean);
        if (!el) return null;
        getFolding?.()?.reveal(el);
        el.scrollIntoView({ block: 'center', behavior: 'smooth' });
        flash(el);
        return el;
      },
      hasAnchor: (thread) => Boolean([thread?.anchor, ...(thread?.focus || [])].map((id) => id && byBid(id)).find(Boolean)),
    };
    return {
      scroller, tin, scheduleOutline, buildOutline, layoutOutline, setOutline,
      selInfo, hideChip, startThread, openThreadId, closeThread,
      sendThread, setCloudMode, scheduleMarks, drawMarks, setThreads,
      askAboutAnnotation, hasOpenThread: () => Boolean(openT),
    };
  };
})();
