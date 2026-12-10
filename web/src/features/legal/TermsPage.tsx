import { Link } from 'react-router-dom'
import { LegalDocument, type LegalSection } from './LegalLayout'
import { fact, MINIMUM_AGE } from './legalConfig'

const F = ({ k }: { k: Parameters<typeof fact>[0] }) => {
  const value = fact(k)
  return value.startsWith('[') ? <span className="legal-placeholder">{value}</span> : <>{value}</>
}

const sections: LegalSection[] = [
  {
    id: 'agreement', title: 'This agreement', body: <>
      <p>These Terms are an agreement between you and <F k="operatorName" />, <F k="postalAddress" /> (“Billket”, “we”), for the use of the Billket Android app, the Billket web app and the Billket service (together, “Billket”). By creating an account or using Billket, you agree to these Terms. Our <Link to="/privacy">Privacy Policy</Link> explains how we handle personal data.</p>
      <p>If you use Billket for a business, you agree on behalf of that business and confirm you are allowed to.</p>
    </>,
  },
  {
    id: 'service', title: 'What Billket is', body: <>
      <p>Billket is software for running a business in India: GST and non-GST billing, quotations, orders, delivery challans, returns, purchases, inventory, parties, payments and expenses, cash and bank records, reports, staff access, and, on supported plans, e-invoices and e-way bills through the government systems.</p>
      <p>Billket works on Android phones and in a web browser, and needs an internet connection. The features and limits of each plan are those shown on the pricing page and in the app when you buy or use it.</p>
    </>,
  },
  {
    id: 'accounts', title: 'Your account', body: <>
      <ul>
        <li>You must be at least {MINIMUM_AGE} years old and able to enter into a contract.</li>
        <li>Give accurate details and keep them up to date.</li>
        <li>Keep your phone, sign-in codes, PINs and devices secure. You are responsible for what is done through your account and your staff's access.</li>
        <li>You decide which staff can use your business and what they can do. Remove access when someone leaves.</li>
        <li>Tell us straight away if you think someone has used your account without permission (section 14). You can sign out all devices from the app.</li>
      </ul>
    </>,
  },
  {
    id: 'your-business', title: 'Your business records', body: <>
      <p>You are responsible for the records you enter and the documents you create in Billket, including tax rates, HSN/SAC codes, GSTINs, invoice numbers, prices and the details of your customers and suppliers. Check documents before you issue or file them.</p>
      <p>When you record other people's personal data, you must have a lawful reason to do so and follow the law that applies to your business, including data protection law. Billket processes that data for you, as described in the Privacy Policy.</p>
      <p>Billket helps you keep accounts and file GST documents. It is not legal, tax or accounting advice; please consult a professional for your own situation. This does not limit our responsibility for faults in Billket itself (section 11).</p>
    </>,
  },
  {
    id: 'plans', title: 'Plans, prices and payment', body: <>
      <ul>
        <li><b>Free plan.</b> Billket has a free plan with the limits shown on the pricing page.</li>
        <li><b>Paid plans</b> are sold for one year at a time, at the price shown when you buy, plus GST. You pay once, through Razorpay. Plans do not renew automatically and we never charge you again without you choosing to buy.</li>
        <li><b>Start and end.</b> A paid plan starts when your payment is confirmed and lasts 365 days. When it ends, your business moves to the free plan's features and limits; your existing records stay in your account.</li>
        <li><b>Upgrades.</b> When you move to a higher plan, the price you paid for your current plan (before GST) is taken off the new plan's price, and the new plan lasts 365 days from the upgrade.</li>
        <li><b>Failed payments.</b> If a payment fails or is reversed, the plan is not activated.</li>
        <li><b>Price changes</b> apply only to purchases made after the change.</li>
        <li><b>Refunds.</b> <F k="refundPolicy" /></li>
      </ul>
    </>,
  },
  {
    id: 'use', title: 'Acceptable use', body: <>
      <p>Do not use Billket to:</p>
      <ul>
        <li>create false invoices or records, evade tax, or commit fraud or any other illegal act;</li>
        <li>access another business's data, or try to get around sign-in, plan limits or security;</li>
        <li>overload, attack, scan or disrupt Billket, or upload malicious code;</li>
        <li>collect or use other people's personal data without a lawful reason;</li>
        <li>copy, resell or reverse-engineer Billket, except where the law allows.</li>
      </ul>
    </>,
  },
  {
    id: 'data', title: 'Who owns what', body: <>
      <p>Your business records belong to you. You allow Billket to store, copy, process and transmit them only as needed to provide Billket to you, to keep it secure, and to meet legal obligations. We claim no ownership of them and do not use them for any other purpose.</p>
      <p>Billket's software, design, name and logo belong to Billket. We give you a personal, non-transferable right to use Billket under these Terms while your account is active.</p>
    </>,
  },
  {
    id: 'availability', title: 'Availability, changes and support', body: <>
      <p>We work to keep Billket available and your data safe, but Billket can be interrupted by maintenance, internet problems, or failures of services it relies on, such as hosting, SMS, payment or government GST systems. We do not promise a particular uptime.</p>
      <p>We may improve or change features. If we remove a feature you pay for, we will tell you in advance. You can export your records at any time while your account exists.</p>
      <p>Support: <F k="supportEmail" />.</p>
    </>,
  },
  {
    id: 'suspension', title: 'Suspension and ending', body: <>
      <p>You can stop using Billket and delete your account at any time (<Link to="/account-deletion">how to delete your account</Link>).</p>
      <p>We may suspend or close an account that breaks these Terms, puts Billket or other users at risk, or where the law requires. Unless the law or a security risk prevents it, we will tell you why first and give you a reasonable chance to fix the problem and to export your records.</p>
    </>,
  },
  {
    id: 'deletion', title: 'Deleting your account', body: <>
      <p>Deleting your account permanently erases your account and all businesses you own with their records from Billket. It cannot be undone. Billket keeps only its own record of the plans you paid for, as the law requires. Deleting your account does not by itself entitle you to a refund. Export your records first if you need them, because your business may be legally required to keep them.</p>
    </>,
  },
  {
    id: 'liability', title: 'Liability', body: <>
      <p>Nothing in these Terms limits rights you have under consumer protection law or liability that cannot be limited by law, including for fraud or gross negligence.</p>
      <p>Subject to that, Billket is not liable for loss caused by information you enter incorrectly, by your own devices or internet connection, or by services outside our control such as government GST systems. Our total liability for any claim is limited to: <F k="liabilityCap" />.</p>
    </>,
  },
  {
    id: 'law', title: 'Law and disputes', body: <>
      <p>These Terms are governed by the laws of India. Please contact us first so we can try to resolve any dispute. Subject to any right you have to approach a consumer commission, the courts at <F k="jurisdictionCity" /> have jurisdiction.</p>
    </>,
  },
  {
    id: 'changes', title: 'Changes to these Terms', body: <>
      <p>We may update these Terms. Each version has a date and version number shown above, and the change history is listed below. For important changes we will tell you in the app or on the website before they take effect and ask you to accept them; if you do not accept, you can stop using Billket and delete your account.</p>
    </>,
  },
  {
    id: 'contact', title: 'Contact', body: <>
      <ul>
        <li>Support: <F k="supportEmail" /></li>
        <li>Privacy: <F k="privacyEmail" /></li>
        <li>Post: <F k="postalAddress" /></li>
      </ul>
    </>,
  },
]

export function TermsPage() {
  return <LegalDocument id="terms" sections={sections} summary={<>
    <p>The rules for using Billket: your account, your records, paid plans (one year, paid once, no automatic renewal), fair use, and what happens if something goes wrong.</p>
  </>} />
}

export default TermsPage
