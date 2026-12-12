// Hover progress popover for shimmering working blocks and refining changes.
(() => {
  'use strict';
  const parts = (window.MarginsEditorParts = window.MarginsEditorParts || {});

  function stepGlyph(status) {
    if (status === 'done') return '✓';
    if (status === 'failed' || status === 'denied') return '✕';
    return status === 'running' ? '●' : '·';
  }

  parts.initRunProgress = function initRunProgress({ $, doc, post, paragraphRuns, scroller }) {
    const runpop = $('#runpop');
    const runprov = $('#runprov');
    const runstop = $('#runstop');
    const runinst = $('#runinst');
    const runact = $('#runact');
    const runsteps = $('#runsteps');
    if (!runpop) return { api: {}, refresh() {}, reset() {} };

    const runsByStep = new Map();
    let activeEl = null;
    let activeStep = null;
    let hideTimer = null;

    function isWorking(el) {
      return Boolean(el && (el.classList.contains('paragraph-working') || el.classList.contains('refining')));
    }

    function stepForElement(el) {
      if (!el) return null;
      if (el.classList.contains('refining')) {
        const step = Number(el.dataset.step);
        return Number.isFinite(step) && step > 0 ? step : null;
      }
      if (el.classList.contains('paragraph-working')) {
        let matched = null;
        for (const [step, bid] of paragraphRuns) {
          if (bid === el.dataset.bid) matched = step;
        }
        return matched;
      }
      return null;
    }

    function renderRun(run, step) {
      const data = run || { step, provider: 'Agent', instruction: '', activity: 'Starting…', waiting: false, canStop: true, steps: [] };
      runprov.textContent = data.provider || 'Agent';
      runstop.hidden = step == null || data.canStop === false;
      runinst.textContent = data.instruction || '';
      runinst.hidden = !data.instruction;
      runact.textContent = data.waiting
        ? 'Waiting for your permission — see the banner above'
        : (data.activity || 'Thinking…');
      runsteps.replaceChildren();
      for (const item of data.steps || []) {
        const row = document.createElement('div');
        row.className = 'runstep ' + (item.status || '');
        const mark = document.createElement('span');
        mark.className = 'st-mark';
        mark.textContent = stepGlyph(item.status);
        const title = document.createElement('span');
        title.className = 'st-title';
        title.textContent = item.title || item.detail || 'Working…';
        row.append(mark, title);
        if (item.detail && item.detail !== item.title) {
          const detail = document.createElement('span');
          detail.className = 'st-detail';
          detail.textContent = item.detail;
          row.appendChild(detail);
        }
        runsteps.appendChild(row);
      }
    }

    function place(el) {
      const rect = el.getBoundingClientRect();
      const art = doc.getBoundingClientRect();
      const width = runpop.offsetWidth || 320;
      const height = runpop.offsetHeight || 120;
      let left;
      let top;
      if (window.innerWidth - art.right >= width + 20) {
        left = art.right + 12;
        top = rect.top - 4;
      } else {
        left = Math.max(10, Math.min(window.innerWidth - width - 10, rect.left));
        if (rect.bottom + 8 + height <= window.innerHeight - 10) top = rect.bottom + 8;
        else if (rect.top - height - 8 >= 46) top = rect.top - height - 8;
        else top = rect.bottom + 8;
      }
      runpop.style.left = left + 'px';
      runpop.style.top = Math.max(46, Math.min(window.innerHeight - height - 10, top)) + 'px';
    }

    function cancelHide() {
      if (hideTimer) { clearTimeout(hideTimer); hideTimer = null; }
    }

    function hide() {
      cancelHide();
      activeEl = null;
      activeStep = null;
      runpop.hidden = true;
      runpop.style.display = 'none';
    }

    function scheduleHide() {
      cancelHide();
      hideTimer = setTimeout(hide, 180);
    }

    function show(el, step) {
      cancelHide();
      const sameTarget = activeEl === el && activeStep === step && !runpop.hidden;
      activeEl = el;
      activeStep = step;
      if (!sameTarget) {
        renderRun(runsByStep.get(step), step);
        runpop.hidden = false;
        runpop.style.display = 'flex';
      }
      place(el);
    }

    doc.addEventListener('mousemove', (e) => {
      if (doc.classList.contains('ro')) { if (activeEl) hide(); return; }
      const target = e.target && e.target.closest
        ? e.target.closest('#doc > .paragraph-working, #doc > .chg.refining')
        : null;
      const step = stepForElement(target);
      if (target && step != null) show(target, step);
      else if (activeEl) scheduleHide();
    });
    doc.addEventListener('mouseleave', () => { if (activeEl) scheduleHide(); });
    runpop.addEventListener('mouseenter', cancelHide);
    runpop.addEventListener('mouseleave', () => { if (activeEl) scheduleHide(); });
    runstop.addEventListener('click', () => { if (activeStep != null) post('stop', { step: activeStep }); });
    (scroller || window).addEventListener('scroll', () => {
      if (!activeEl) return;
      if (activeEl.isConnected && isWorking(activeEl)) place(activeEl);
      else hide();
    }, { passive: true });

    function refresh() {
      if (activeEl && (!activeEl.isConnected || !isWorking(activeEl))) hide();
    }

    function reset() {
      runsByStep.clear();
      hide();
    }

    function setWorkingRuns(list) {
      runsByStep.clear();
      for (const item of list || []) {
        if (item && typeof item.step === 'number') runsByStep.set(item.step, item);
      }
      if (!activeEl) return;
      if (!activeEl.isConnected || !isWorking(activeEl)) { hide(); return; }
      renderRun(runsByStep.get(activeStep), activeStep);
      place(activeEl);
    }

    return { api: { setWorkingRuns }, refresh, reset };
  };
})();
