// Generated content blocks for Billket Docs ({{name}} in Markdown). Shared by the
// browser and the build script so the pre-rendered page and the live page match.

const rupees = (n) => (n === 0 ? '₹0' : `₹${n.toLocaleString('en-IN')}`)
const cell = (value) => {
  if (value === true) return '<span class="docs-yes" aria-label="Included">✓</span>'
  if (value === false) return '<span class="docs-no" aria-label="Not included">—</span>'
  if (value === -1) return 'Unlimited'
  if (typeof value === 'number') return value.toLocaleString('en-IN')
  return String(value)
}

/**
 * @param {any} plans contents of data/plans.json
 * @param {{ supportEmail?: string | null }} [facts] owner facts from features/legal/legalConfig.ts
 */
export function buildComponents(plans, facts = {}) {
  const head = `<tr><th scope="col">Feature</th>${plans.tiers.map(t => `<th scope="col">${t.name}</th>`).join('')}</tr>`
  const price = `<tr><th scope="row">Price a year (plus 18% GST)</th>${plans.tiers.map(t => `<td>${rupees(t.price)}</td>`).join('')}</tr>`
  const groups = plans.groups.map(g =>
    `<tr class="docs-table-group"><th scope="rowgroup" colspan="${plans.tiers.length + 1}">${g.title}</th></tr>` +
    g.rows.map(r => `<tr><th scope="row">${r.label}</th>${r.values.map(v => `<td>${cell(v)}</td>`).join('')}</tr>`).join('')).join('')
  const planTable = `<div class="docs-table docs-plan-table" role="region" tabindex="0" aria-label="Billket plans compared"><table><thead>${head}</thead><tbody>${price}${groups}</tbody></table></div>`

  const priceList = `<div class="docs-table" role="region" tabindex="0" aria-label="Plan prices"><table><thead><tr><th scope="col">Plan</th><th scope="col">Price a year</th><th scope="col">With 18% GST</th></tr></thead><tbody>${plans.tiers.map(t =>
    `<tr><th scope="row">${t.name}</th><td>${rupees(t.price)}</td><td>${rupees(Math.round(t.price * 1.18))}</td></tr>`).join('')}</tbody></table></div>`

  // Never invent contact details: show them only once the owner has set them in legalConfig.ts.
  const email = facts.supportEmail
  const support = email
    ? `<p class="docs-support">Email Billket support at <a href="mailto:${email}">${email}</a>. Include your business name and registered mobile number, but never your OTP or PIN.</p>`
    : `<p class="docs-support">Billket's support contact details haven't been published yet. To delete your account, use the <a href="/account-deletion">account deletion page</a>, which works without contacting support.</p>`

  return { 'plan-table': planTable, 'plan-prices': priceList, 'support-contact': support }
}
