/**
 * Versions of Billket's legal documents. Keep in step with web/src/features/legal/legalConfig.ts
 * and app/lib/core/legal_links.dart.
 *
 * TERMS_VERSION stays null while the Terms are an unapproved draft: the server
 * then refuses to record anyone as having accepted them. Set it (for example
 * "2027-01-15") when the owner and a lawyer have approved the published text.
 */
export const TERMS_VERSION: string | null = process.env.LEGAL_TERMS_VERSION?.trim() || null;
export const PRIVACY_VERSION: string | null = process.env.LEGAL_PRIVACY_VERSION?.trim() || null;

export function legalStatusFor(user: { termsVersion: string | null; termsAcceptedAt: Date | null }) {
  return {
    termsVersion: TERMS_VERSION,
    privacyVersion: PRIVACY_VERSION,
    published: TERMS_VERSION !== null,
    acceptedTermsVersion: user.termsVersion,
    acceptedAt: user.termsAcceptedAt ? user.termsAcceptedAt.toISOString() : null,
    needsAcceptance: TERMS_VERSION !== null && user.termsVersion !== TERMS_VERSION,
  };
}
