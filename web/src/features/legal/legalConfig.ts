/**
 * One place for Billket's legal facts and links. Keep in step with
 * backend/src/services/legal.ts and app/lib/core/legal_links.dart.
 *
 * Every value that is null below is a decision or fact only the owner can
 * give (see docs/legal/LEGAL_OWNER_DECISIONS.md). While any of them is
 * missing, or `approved` is false, the pages show a "Draft" notice and the
 * apps do not record anyone as having accepted the Terms.
 */

export type LegalDocumentId = 'privacy' | 'terms' | 'account-deletion'

export type LegalOwnerFacts = {
  /** Registered legal name of the person or company that operates Billket. */
  operatorName: string | null
  /** Sole proprietor, partnership, LLP, private limited company… */
  operatorType: string | null
  /** Registered postal address. */
  postalAddress: string | null
  supportEmail: string | null
  privacyEmail: string | null
  /** Grievance Officer required by IT (SPDI) Rules 2011, rule 5(9). */
  grievanceOfficerName: string | null
  grievanceOfficerEmail: string | null
  /** City whose courts have jurisdiction (Terms). */
  jurisdictionCity: string | null
  /** Refund policy text the owner has decided on. */
  refundPolicy: string | null
  /** Liability cap the owner and a lawyer have agreed. */
  liabilityCap: string | null
}

export const LEGAL_OWNER_FACTS: LegalOwnerFacts = {
  operatorName: null,
  operatorType: null,
  postalAddress: null,
  supportEmail: null,
  privacyEmail: null,
  grievanceOfficerName: null,
  grievanceOfficerEmail: null,
  jurisdictionCity: null,
  refundPolicy: null,
  liabilityCap: null,
}

export type LegalDocumentMeta = {
  id: LegalDocumentId
  path: string
  title: string
  description: string
  /** Version shown on the page and sent to the server when accepted. */
  version: string
  effectiveDate: string | null
  lastUpdated: string
  history: { version: string; date: string; summary: string }[]
}

export const LEGAL_DOCUMENTS: Record<LegalDocumentId, LegalDocumentMeta> = {
  privacy: {
    id: 'privacy',
    path: '/privacy',
    title: 'Privacy Policy',
    description: 'How Billket collects, uses, shares, keeps and deletes personal data, and how to use your privacy rights.',
    version: 'draft-2026-12-10',
    effectiveDate: null,
    lastUpdated: '2026-12-10',
    history: [{ version: 'draft-2026-12-10', date: '2026-12-10', summary: 'First draft, written from how Billket actually works. Awaiting owner details and legal review.' }],
  },
  terms: {
    id: 'terms',
    path: '/terms',
    title: 'Terms of Service',
    description: 'The agreement between Billket and the businesses that use it: accounts, plans and payments, acceptable use, data and liability.',
    version: 'draft-2026-12-10',
    effectiveDate: null,
    lastUpdated: '2026-12-10',
    history: [{ version: 'draft-2026-12-10', date: '2026-12-10', summary: 'First draft. Awaiting owner decisions (refunds, jurisdiction, liability) and legal review.' }],
  },
  'account-deletion': {
    id: 'account-deletion',
    path: '/account-deletion',
    title: 'Delete your Billket account',
    description: 'How to delete your Billket account and business data from the app or this website, what is deleted, and what Billket must keep.',
    version: 'draft-2026-12-10',
    effectiveDate: null,
    lastUpdated: '2026-12-10',
    history: [{ version: 'draft-2026-12-10', date: '2026-12-10', summary: 'First version.' }],
  },
}

/**
 * Turned on only after the owner has filled in every fact above and a lawyer
 * has reviewed the text. Until then the pages say they are drafts.
 */
export const LEGAL_APPROVED = false

/** Minimum age to use Billket (Indian Contract Act s.11; DPDP Act s.9). Owner to confirm. */
export const MINIMUM_AGE = 18

/** How long server logs are currently kept (matches the CloudWatch setting). */
export const SERVER_LOG_RETENTION = '30 days'

/** How long Billket keeps its own payment records after an account is deleted. */
export const PAYMENT_RECORD_RETENTION = '8 years after the end of the financial year of the payment'

export const PUBLIC_SITE_URL = ((import.meta.env.VITE_PUBLIC_SITE_URL as string | undefined)?.trim() || 'https://billket.com').replace(/\/$/, '')

/** Canonical, production address of a legal page (used in metadata and store listings). */
export function canonicalUrl(id: LegalDocumentId) {
  return `${PUBLIC_SITE_URL}${LEGAL_DOCUMENTS[id].path}`
}

export const LEGAL_PATHS = new Set(Object.values(LEGAL_DOCUMENTS).map(doc => doc.path))

const FACT_LABELS: Record<keyof LegalOwnerFacts, string> = {
  operatorName: 'Operator legal name',
  operatorType: 'Type of business entity',
  postalAddress: 'Registered postal address',
  supportEmail: 'Support email',
  privacyEmail: 'Privacy contact email',
  grievanceOfficerName: 'Grievance Officer name',
  grievanceOfficerEmail: 'Grievance Officer email',
  jurisdictionCity: 'Courts with jurisdiction',
  refundPolicy: 'Refund policy',
  liabilityCap: 'Liability limit',
}

export function missingOwnerFacts(facts: LegalOwnerFacts = LEGAL_OWNER_FACTS) {
  return (Object.keys(FACT_LABELS) as (keyof LegalOwnerFacts)[]).filter(key => !facts[key]).map(key => FACT_LABELS[key])
}

export function isLegalPublished(facts: LegalOwnerFacts = LEGAL_OWNER_FACTS) {
  return LEGAL_APPROVED && missingOwnerFacts(facts).length === 0
}

/** The value, or a visible marker that the owner still has to supply it. */
export function fact(key: keyof LegalOwnerFacts) {
  return LEGAL_OWNER_FACTS[key] ?? `[${FACT_LABELS[key]} — to be confirmed]`
}
