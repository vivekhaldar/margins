// Link popover, clipboard attribution, and image insertion for Margins editor.
(() => {
  'use strict';
  const parts = (window.MarginsEditorParts = window.MarginsEditorParts || {});
  const $ = (s) => document.querySelector(s);
  const doc = $('#doc');
  let post, SAFE_IMG, keepAttr, trackedDiff, normalize, noteEdit, state, getAnnotations, captureAnnotationInput;
  // ---------- links ----------
  const lpop = $('#lpop'), lview = $('#lview'), ledit = $('#ledit'), lurl = $('#lurl'), lhref = $('#lhref');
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
      // No selection: link the word under the caret, if any.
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
  $('#scroll').addEventListener('scroll', () => { if (lpop.dataset.mode) { if (linkEl && lpop.dataset.mode === 'view') showLinkView(linkEl); else hideLinkPop(); } });

  // Paste a URL over selected text → link it.
  const ANNOTATION_CLIPBOARD = 'application/x-margins-attribution+json';
  function cleanSelectionHTML(range) {
    const container = document.createElement('div'); container.appendChild(range.cloneContents());
    // Copied apps carry their source (data-app-src survives partial clones), not their live DOM.
    const copy = window.MarginsLiveApps?.inertClone(container) || container;
    window.MarginsTrackedDiff?.strip(copy);
    return cleanCopy(copy);
  }
  function cleanCopy(container) {
    container.querySelectorAll('.tools,.rb,.chg > del').forEach(el => el.remove());
    container.querySelectorAll('.chg').forEach(el => el.replaceWith(...(el.querySelector(':scope > ins')?.childNodes || [])));
    container.querySelectorAll('ins').forEach(el => el.replaceWith(...el.childNodes));
    container.querySelectorAll('*').forEach(el => {
      if (window.MarginsLiveApps?.insideApp(el)) return;
      [...el.attributes].forEach(attr => { if (!keepAttr(el, attr.name)) el.removeAttribute(attr.name); });
    });
    return container.innerHTML;
  }
  function copyAnnotations(e) {
    if (!getAnnotations() || !e.clipboardData) return;
    const selection = getAnnotations().selectionFromDOM(), native = getSelection();
    if (!selection || !native.rangeCount) return;
    e.clipboardData.setData('text/plain', selection.text);
    e.clipboardData.setData('text/html', cleanSelectionHTML(native.getRangeAt(0)));
    e.clipboardData.setData(ANNOTATION_CLIPBOARD, JSON.stringify(getAnnotations().clipboardPayload(selection)));
    e.preventDefault();
    if (e.type === 'cut' && !doc.classList.contains('ro')) { captureAnnotationInput({inputType: 'deleteByCut'}); document.execCommand('delete'); }
  }
  function parseAnnotationClipboard(transfer) {
    const raw = transfer?.getData(ANNOTATION_CLIPBOARD);
    if (!raw) return null;
    try {
      return JSON.parse(raw);
    } catch (err) {
      console.warn('Ignoring malformed annotation clipboard payload:', err);
      return null;
    }
  }
  doc.addEventListener('copy', copyAnnotations);
  doc.addEventListener('cut', copyAnnotations);
  doc.addEventListener('dragstart', e => {
    const selection = getAnnotations()?.selectionFromDOM(), native = getSelection();
    if (!selection || !e.dataTransfer || !native.rangeCount) return;
    e.dataTransfer.setData(ANNOTATION_CLIPBOARD, JSON.stringify(getAnnotations().clipboardPayload(selection)));
    e.dataTransfer.setData('text/plain', selection.text);
    e.dataTransfer.setData('text/html', cleanSelectionHTML(native.getRangeAt(0)));
  });
  doc.addEventListener('drop', e => {
    if (!getAnnotations() || doc.classList.contains('ro') || imageFiles(e.dataTransfer).length) return;
    const range = document.caretRangeFromPoint?.(e.clientX, e.clientY);
    if (!range || !doc.contains(range.startContainer)) return;
    const start = getAnnotations().offsetForDOM(range.startContainer, range.startOffset);
    if (start == null) return;
    const payload = parseAnnotationClipboard(e.dataTransfer);
    const text = getAnnotations().getState().text;
    state.annotationPaste = {start, after: text.slice(start), payload, kind: 'drop'};
    state.annotationInput = {origin: 'pasted'};
    setTimeout(() => { state.annotationPaste = null; }, 0);
  }, true);
  doc.addEventListener('paste', e => {
    if (!getAnnotations() || doc.classList.contains('ro')) return;
    getAnnotations().sync({silent: true});
    const selection = getAnnotations().selectionFromDOM(), offset = selection ? selection.start : getAnnotations().getCaretOffset();
    if (offset == null) return;
    const payload = parseAnnotationClipboard(e.clipboardData);
    const text = getAnnotations().getState().text;
    state.annotationPaste = {start: offset, after: text.slice(selection ? selection.end : offset), payload};
    state.annotationInput = {origin: 'pasted'};
    // Do not let a cancelled paste carry attribution into the next keystroke.
    setTimeout(() => { state.annotationPaste = null; }, 0);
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
  // Remember where the caret was so menu-driven inserts land there even after focus moves away.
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
    return `data:${mime};base64,${data}`; // standalone (browser) testing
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

  parts.initLinksMedia = (ctx) => {
    ({post, SAFE_IMG, keepAttr, trackedDiff, normalize, noteEdit, state, getAnnotations, captureAnnotationInput} = ctx);
    window.MarginsLiveApps?.connect({selectionHTML: cleanSelectionHTML, noteEdit});
    return {
      lurl, openURL, hideLinkPop, syncLinkPop, editLink, insertImage,
    };
  };
})();
