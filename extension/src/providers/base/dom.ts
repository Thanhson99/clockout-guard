export function normalize(text: string): string {
  return text.normalize('NFC').replace(/\u00a0/g, ' ').trim();
}

export function visible(element: HTMLElement): boolean {
  return !element.closest('[hidden], [aria-hidden="true"]')
    && (!element.checkVisibility || element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true }));
}

export function visibleNodeText(node: Node): string {
  if (node.nodeType === 3) return node.textContent ?? '';
  if (node.nodeType !== 1) return '';
  const element = node as HTMLElement;
  return !element.matches('script, style, template') && visible(element) ? visibleText(element) : '';
}

export function visibleText(element: HTMLElement): string {
  // Separate inline elements can render without a text separator between the label and time.
  return normalize([...element.childNodes].map(visibleNodeText).join(' '));
}
