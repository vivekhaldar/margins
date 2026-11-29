// Links, clipboard provenance/URL paste, images, and document outline for the Margins editor.
(() => {
  'use strict';
  const ANNOTATION_CLIPBOARD = 'application/x-margins-attribution+json';
  const RAIL_MIN_WIDTH = 940;

  function parseClipboardPayload(transfer) {
    const raw = transfer?.getData(ANNOTATION_CLIPBOARD);
    if (!raw) return null;
    try { return JSON.parse(raw); }
    catch (err) { console.debug('Ignoring malformed annotation clipboard payload', err); return null; }
  }

  function create(ctx) {
    const { $, doc, scroller, post, trackedDiff, hygiene, getAnnotations,
      captureAnnotationInput, setAnnotationPaste, setAnnotationInput, noteEdit, flash } = ctx;
    const { SAFE_IMG, keepAttr, isChg, tops, insOf, clean, normalize } = hygiene;

    // ---------- links ----------
    const lpop = $('#lpop'), lurl = $('#lurl'), lhref = $('#lhref');
    let linkEl = null, linkRange = null;

    function normalizeURL(s) {
      s = (s || '').trim();
      if (!s) return '';
      if (/^\s*javascript:/i.test(s)) return '';
      if (/^[a-z][a-z0-9+.-]*:/i.test(s) || s.startsWith('#') || s.startsWith('/')) return s;
      if (/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s)) return 'mailto:' + s;
      return 'https://' + s;
    }
    const looksLikeURL = (s) => /^(https?:\/\/|mailto:|www\.)\S+$/i.test(s.trim()) || /^[\w-]+(\.[\w-]+)+(\/\S*)?$/.test(s.trim());
    function openURL(href) { if (href) post('openURL', { url: normalizeURL(href) }); }

    function linkAtSelection() {
      const s = getSelection();
      if (!s || !s.rangeCount) return null;
      let n = s.anchorNode;
      if (n && n.nodeType === 3) n = n.parentNode;
      const a = n && n.closest ? n.closest('a[href]') : null;
      return a && doc.contains(a) ? a : null;
    }
    function placePop(rect) {
      lpop.style.display = 'block';
      const top = rect.bottom + 6 + lpop.offsetHeight > window.innerHeight ? rect.top - lpop.offsetHeight - 6 : rect.bottom + 6;
      lpop.style.top = Math.max(46, top) + 'px';
      lpop.style.left = Math.max(10, Math.min(window.innerWidth - lpop.offsetWidth - 10, rect.left)) + 'px';
    }
    function hideLinkPop() { lpop.style.display = 'none'; lpop.dataset.mode = ''; linkEl = null; }
    function showLinkView(a) {
      linkEl = a;
      lpop.dataset.mode = 'view';
      const href = a.getAttribute('href');
      lhref.textContent = href.replace(/^mailto:/, '');
      lhref.title = href;
      placePop(a.getBoundingClientRect());
    }
    function syncLinkPop() {
      if (lpop.dataset.mode === 'edit' || doc.classList.contains('ro')) return;
      const a = linkAtSelection();
      if (a && a.isContentEditable) showLinkView(a); else if (lpop.dataset.mode === 'view') hideLinkPop();
    }
    document.addEventListener('selectionchange', () => { if (document.activeElement !== lurl) syncLinkPop(); });

    function editLink() {
      if (doc.classList.contains('ro')) return;
      trackedDiff?.suspend();
      const s = getSelection();
      if (!s || !s.rangeCount || !doc.contains(s.anchorNode)) return;
      const a = linkAtSelection();
      if (a && !a.isContentEditable) return;
      linkEl = a;
      linkRange = s.getRangeAt(0).cloneRange();
      if (!a && linkRange.collapsed) {
        s.modify('move', 'backward', 'word'); s.modify('extend', 'forward', 'word');
        linkRange = s.getRangeAt(0).cloneRange();
        if (!linkRange.toString().trim()) return;
      }
      if (a && a.closest('del')) return;
      const r = (a || linkRange).getBoundingClientRect();
      lpop.dataset.mode = 'edit';
      lurl.value = a ? a.getAttribute('href') : (looksLikeURL(linkRange.toString()) ? linkRange.toString().trim() : '');
      placePop(r);
      lurl.focus(); lurl.select();
    }
    function restoreRange() {
      const s = getSelection();
      s.removeAllRanges();
      if (linkRange) s.addRange(linkRange);
    }
    function applyLink() {
      const url = normalizeURL(lurl.value);
      const a = linkEl;
      doc.focus();
      restoreRange();
      if (!url) { if (a) unlink(a); hideLinkPop(); return; }
      if (a) { a.setAttribute('href', url); noteEdit(a); }
      else {
        document.execCommand('createLink', false, url);
        const s = getSelection();
        if (s.rangeCount) s.collapseToEnd();
      }
      hideLinkPop();
      const now = linkAtSelection() || a;
      if (now) showLinkView(now);
    }
    function unlink(a) {
      const parent = a.parentNode;
      while (a.firstChild) parent.insertBefore(a.firstChild, a);
      a.remove();
      parent.normalize();
      noteEdit(parent);
    }
    $('#lopen').addEventListener('click', () => { if (linkEl) openURL(linkEl.getAttribute('href')); });
    lhref.addEventListener('click', () => { if (linkEl) openURL(linkEl.getAttribute('href')); });
    $('#ledbtn').addEventListener('click', () => {
      const a = linkEl; if (!a) return;
      const r = document.createRange(); r.selectNodeContents(a);
      const s = getSelection(); s.removeAllRanges(); s.addRange(r);
      editLink();
    });
    $('#lrm').addEventListener('click', () => { if (linkEl) { unlink(linkEl); hideLinkPop(); } });
    lpop.addEventListener('mousedown', (e) => { if (e.target !== lurl) e.preventDefault(); });
    lurl.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') { e.preventDefault(); applyLink(); }
      else if (e.key === 'Escape') { e.preventDefault(); hideLinkPop(); doc.focus(); restoreRange(); }
    });
    document.addEventListener('mousedown', (e) => { if (lpop.dataset.mode === 'edit' && !lpop.contains(e.target)) hideLinkPop(); });
    doc.addEventListener('scroll', hideLinkPop);
    scroller.addEventListener('scroll', () => { if (lpop.dataset.mode) { if (linkEl && lpop.dataset.mode === 'view') showLinkView(linkEl); else hideLinkPop(); } });

    // ---------- clipboard & provenance ----------
    function cleanSelectionHTML(range) {
      const container = document.createElement('div'); container.appendChild(range.cloneContents());
      window.MarginsTrackedDiff?.strip(container);
      container.querySelectorAll('.tools,.rb,.chg > del').forEach(el => el.remove());
      container.querySelectorAll('.chg').forEach(el => el.replaceWith(...(el.querySelector(':scope > ins')?.childNodes || [])));
      container.querySelectorAll('ins').forEach(el => el.replaceWith(...el.childNodes));
      container.querySelectorAll('*').forEach(el => [...el.attributes].forEach(attr => { if (!keepAttr(el, attr.name)) el.removeAttribute(attr.name); }));
      return container.innerHTML;
    }
    function copyAnnotations(e) {
      const annotations = getAnnotations();
      if (!annotations || !e.clipboardData) return;
      const selection = annotations.selectionFromDOM(), native = getSelection();
      if (!selection || !native.rangeCount) return;
      e.clipboardData.setData('text/plain', selection.text);
      e.clipboardData.setData('text/html', cleanSelectionHTML(native.getRangeAt(0)));
      e.clipboardData.setData(ANNOTATION_CLIPBOARD, JSON.stringify(annotations.clipboardPayload(selection)));
      e.preventDefault();
      if (e.type === 'cut' && !doc.classList.contains('ro')) { captureAnnotationInput({inputType: 'deleteByCut'}); document.execCommand('delete'); }
    }
    doc.addEventListener('copy', copyAnnotations);
    doc.addEventListener('cut', copyAnnotations);
    doc.addEventListener('dragstart', e => {
      const annotations = getAnnotations();
      const selection = annotations?.selectionFromDOM(), native = getSelection();
      if (!selection || !e.dataTransfer || !native.rangeCount) return;
      e.dataTransfer.setData(ANNOTATION_CLIPBOARD, JSON.stringify(annotations.clipboardPayload(selection)));
      e.dataTransfer.setData('text/plain', selection.text);
      e.dataTransfer.setData('text/html', cleanSelectionHTML(native.getRangeAt(0)));
    });
    doc.addEventListener('drop', e => {
      const annotations = getAnnotations();
      if (!annotations || doc.classList.contains('ro') || imageFiles(e.dataTransfer).length) return;
      const range = document.caretRangeFromPoint?.(e.clientX, e.clientY);
      if (!range || !doc.contains(range.startContainer)) return;
      const start = annotations.offsetForDOM(range.startContainer, range.startOffset);
      if (start == null) return;
      const payload = parseClipboardPayload(e.dataTransfer);
      const text = annotations.getState().text;
      setAnnotationPaste({start, after: text.slice(start), payload, kind: 'drop'});
      setAnnotationInput({origin: 'pasted'});
      setTimeout(() => { setAnnotationPaste(null); }, 0);
    }, true);
    doc.addEventListener('paste', e => {
      const annotations = getAnnotations();
      if (!annotations || doc.classList.contains('ro')) return;
      annotations.sync({silent: true});
      const selection = annotations.selectionFromDOM(), offset = selection ? selection.start : annotations.getCaretOffset();
      if (offset == null) return;
      const payload = parseClipboardPayload(e.clipboardData);
      const text = annotations.getState().text;
      setAnnotationPaste({start: offset, after: text.slice(selection ? selection.end : offset), payload});
      setAnnotationInput({origin: 'pasted'});
      setTimeout(() => { setAnnotationPaste(null); }, 0);
    }, true);
    doc.addEventListener('paste', (e) => {
      const text = (e.clipboardData && e.clipboardData.getData('text/plain')) || '';
      const s = getSelection();
      if (!looksLikeURL(text) || !s || !s.rangeCount || s.isCollapsed) return;
      e.preventDefault();
      document.execCommand('createLink', false, normalizeURL(text));
      s.collapseToEnd();
    });

    // ---------- images ----------
    let lastRange = null;
    document.addEventListener('selectionchange', () => {
      const s = getSelection();
      if (s && s.rangeCount && doc.contains(s.anchorNode) && !doc.classList.contains('ro')) lastRange = s.getRangeAt(0).cloneRange();
    });
    const imageFiles = (dt) => [...((dt && dt.files) || [])].filter((f) => /^image\//.test(f.type));
    function readBase64(file) {
      return new Promise((res, rej) => {
        const r = new FileReader();
        r.onload = () => res(String(r.result).split(',')[1] || '');
        r.onerror = rej;
        r.readAsDataURL(file);
      });
    }
    async function storeImage(mime, data) {
      const h = window.webkit && webkit.messageHandlers && webkit.messageHandlers.assets;
      if (h) { try { return await h.postMessage({ mime, data }); } catch (_) { return null; } }
      return `data:${mime};base64,${data}`;
    }
    function insertImage(src, alt) {
      if (doc.classList.contains('ro') || !SAFE_IMG.test(src || '')) return false;
      doc.focus();
      const s = getSelection();
      s.removeAllRanges();
      if (lastRange && doc.contains(lastRange.startContainer)) s.addRange(lastRange);
      else { const r = document.createRange(); r.selectNodeContents(doc); r.collapse(false); s.addRange(r); }
      trackedDiff?.suspend();
      const marker = 'margins-img-' + Math.random().toString(36).slice(2);
      document.execCommand('insertImage', false, src + '#' + marker);
      const img = [...doc.querySelectorAll('img')].find((i) => i.getAttribute('src').endsWith('#' + marker));
      if (!img) return false;
      img.removeAttribute('style');
      img.setAttribute('src', src);
      img.setAttribute('alt', alt || '');
      normalize();
      noteEdit(img);
      return true;
    }
    async function insertFiles(files) {
      for (const f of files) {
        const src = await storeImage(f.type, await readBase64(f));
        if (src) insertImage(src, f.name.replace(/\.[^.]+$/, ''));
      }
    }
    doc.addEventListener('paste', (e) => {
      const files = imageFiles(e.clipboardData);
      if (!files.length || doc.classList.contains('ro')) return;
      e.preventDefault();
      e.stopImmediatePropagation();
      insertFiles(files);
    }, true);
    doc.addEventListener('dragover', (e) => { if (e.dataTransfer && [...e.dataTransfer.types].includes('Files')) e.preventDefault(); });
    doc.addEventListener('drop', (e) => {
      const files = imageFiles(e.dataTransfer);
      if (!files.length || doc.classList.contains('ro')) return;
      e.preventDefault();
      const pos = document.caretRangeFromPoint && document.caretRangeFromPoint(e.clientX, e.clientY);
      if (pos && doc.contains(pos.startContainer)) lastRange = pos;
      insertFiles(files);
    });

    // ---------- outline ----------
    const outline = $('#outline'), otoc = $('#otoc'), oticks = $('#oticks');
    let outlineOn = true, outlineTimer = null, heads = [];
    function scheduleOutline() { clearTimeout(outlineTimer); outlineTimer = setTimeout(buildOutline, 120); }
    function outlineHeads() {
      const out = [];
      let cur = null;
      tops().forEach((el) => {
        const hs = /^H[1-3]$/.test(el.tagName) ? [el] : isChg(el) ? [...(insOf(el) || el).querySelectorAll('h1,h2,h3')] : [];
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
    function setOutline(on) { outlineOn = !!on; buildOutline(); }

    return { lurl, openURL, editLink, hideLinkPop, syncLinkPop, insertImage, setOutline, buildOutline, scheduleOutline, layoutOutline };
  }

  window.MarginsEditorMedia = { create };
})();
