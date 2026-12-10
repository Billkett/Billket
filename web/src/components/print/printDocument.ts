/** Opens the print dialog; "Save as PDF" suggests the document's own name. */
export function printDocument(fileName?: string) {
  const before = document.title
  if (fileName) document.title = fileName.replace(/[\\/:*?"<>|]+/g, '-')
  const restore = () => { document.title = before; window.removeEventListener('afterprint', restore) }
  window.addEventListener('afterprint', restore)
  window.print()
  // Some browsers do not fire afterprint; put the title back anyway.
  window.setTimeout(restore, 4000)
}
