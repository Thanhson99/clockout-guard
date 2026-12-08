/** A trailing debounce with a bounded delay during continuous DOM updates. */
export function observe(document: Document, check: () => void): () => void {
  const Observer = document.defaultView?.MutationObserver;
  if (!Observer || !document.documentElement) return () => {};
  let timer: ReturnType<typeof setTimeout> | undefined;
  let pendingSince = 0;
  const observer = new Observer(() => {
    const now = Date.now();
    if (!pendingSince) pendingSince = now;
    clearTimeout(timer);
    timer = setTimeout(() => {
      pendingSince = 0;
      check();
    }, Math.max(0, Math.min(700, 3000 - (now - pendingSince))));
  });
  observer.observe(document.documentElement, {
    subtree: true,
    childList: true,
    characterData: true,
    attributes: true,
    attributeFilter: ['aria-label', 'aria-busy', 'datetime', 'hidden', 'aria-hidden'],
  });
  return () => {
    clearTimeout(timer);
    observer.disconnect();
  };
}
