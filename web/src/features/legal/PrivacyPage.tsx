import type { ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { LegalDocument, type LegalSection } from './LegalLayout'
import { fact, MINIMUM_AGE, PAYMENT_RECORD_RETENTION, SERVER_LOG_RETENTION } from './legalConfig'

const F = ({ k }: { k: Parameters<typeof fact>[0] }) => {
  const value = fact(k)
  return value.startsWith('[') ? <span className="legal-placeholder">{value}</span> : <>{value}</>
}

const Table = ({ head, rows }: { head: string[]; rows: ReactNode[][] }) => <div className="legal-table-wrap"><table>
  <thead><tr>{head.map(h => <th key={h} scope="col">{h}</th>)}</tr></thead>
  <tbody>{rows.map((r, i) => <tr key={i}>{r.map((c, j) => <td key={j}>{c}</td>)}</tr>)}</tbody>
</table></div>

const sections: LegalSection[] = [
  {
    id: 'scope', title: 'Who we are and what this policy covers', body: <>
      <p>Billket is billing, GST invoicing, inventory and accounting software for businesses in India. It is made up of the Billket Android app, the Billket web app, and the Billket servers they connect to. Billket is operated by <F k="operatorName" /> (<F k="operatorType" />), <F k="postalAddress" /> (“Billket”, “we”, “us”).</p>
      <p>This policy covers personal data that Billket handles when you create and use a Billket account, when you visit this website, and when you pay for a Billket plan. It applies to business owners who hold a Billket account, staff members a business adds to Billket, and people whose details a business records in Billket, such as its customers and suppliers.</p>
      <p>Billket needs an internet connection: the apps work with data stored on Billket's servers, and keep a working copy on your phone or in your browser.</p>
      <p>“Personal data” means any information about an identifiable individual. “Business data” means the records a business keeps in Billket, such as bills, parties, items and payments; much of it includes personal data about that business's customers, suppliers and staff.</p>
    </>,
  },
  {
    id: 'roles', title: 'Our role: your data and your customers’ data', body: <>
      <p>Billket handles personal data in two different roles, and your rights and our duties depend on which one applies.</p>
      <ul>
        <li><b>Your account, sign-in and payments to Billket.</b> We decide why and how this data is used, so we are responsible for it (a “Data Fiduciary” under India's Digital Personal Data Protection Act, 2023).</li>
        <li><b>Business data you enter about other people</b>, such as customers, suppliers and staff. Your business decides what to record and why, so your business is responsible for it. Billket stores and processes it only to provide the service to your business (acting as a “Data Processor” for your business).</li>
      </ul>
      <p>If you are a customer, supplier or staff member of a business that uses Billket and want to see, correct or delete your details, please contact that business first. If you cannot reach it, contact us (section 15) and we will pass on your request and help where we can.</p>
      <p>If you enter other people's details in Billket, you are responsible for having a lawful reason to do so and for telling them how you use their data, as your own obligations under law require.</p>
    </>,
  },
  {
    id: 'collect', title: 'What we collect', body: <>
      <h3>Information you give us</h3>
      <Table head={['What', 'Details', 'Needed?']} rows={[
        ['Sign-in details', 'Your mobile number (for a one-time code), or your Google account name and email if you sign in with Google in the app. Staff sign in with a mobile number and a PIN set by their business; we keep only a secure hash of the PIN.', 'Yes, to create and secure an account'],
        ['Business profile', 'Business name, owner name, phone, email, address, state, city, PIN code, GSTIN, PAN, logo, signature, website, invoice settings.', 'Business name is needed; the rest is optional but used on bills'],
        ['Business records', 'Customers and suppliers (names, phone and WhatsApp numbers, emails, addresses, GSTINs, balances), items and stock, bills, quotations, orders, delivery challans, returns, payments, expenses, cheques, bank and cash accounts, staff names, phone numbers and roles.', 'Only what you choose to record'],
        ['GST portal login', 'If you use e-invoice or e-way bill, the username and password for the government NIC portal, and the session it returns.', 'Optional'],
        ['Cloud backups', 'Backup files you upload from the app (up to 50 MB each).', 'Optional (paid plans)'],
        ['Messages to us', 'What you send when you contact support or make a privacy request.', 'Optional'],
      ]} />
      <h3>Information collected automatically</h3>
      <Table head={['What', 'Details']} rows={[
        ['Device and app', 'A device identifier created by the app, device name and type, app version, and sync status (how many changes are waiting), so your phones stay in step and you can see which devices use your business.'],
        ['Server logs', 'IP address, time, the address requested, the result, and the account or business identifier. Passwords, PINs, one-time codes and sign-in tokens are removed from logs before they are written.'],
        ['Errors in the app', 'The Android app keeps a list of recent errors on your phone so you can see what went wrong. It is not sent to us.'],
      ]} />
      <h3>Information from others</h3>
      <ul>
        <li><b>Google</b>, when you sign in with Google in the app: your name, email address and Google account identifier.</li>
        <li><b>Razorpay</b>, when you pay: whether the payment succeeded, its payment and order identifiers, the amount and the time.</li>
        <li><b>GST services</b>, when you look up a GSTIN or create an e-invoice or e-way bill: public registration details of the GSTIN, and the invoice reference number, acknowledgement and QR code returned by the government system.</li>
      </ul>
      <p>We do not collect your location, contacts, call logs or photos other than the images you choose to add (such as a logo or signature). We do not use advertising identifiers and we do not sell personal data.</p>
    </>,
  },
  {
    id: 'use', title: 'How we use it', body: <>
      <ul>
        <li>To create your account, verify your mobile number or Google sign-in, and keep you signed in.</li>
        <li>To provide Billket: create and store bills and records, calculate GST and reports, keep your devices in sync, send reminders on your phone, and restore backups.</li>
        <li>To file e-invoices and e-way bills with the government system when you ask us to.</li>
        <li>To sell, activate and account for Billket plans, and to keep Billket's own tax and accounting records.</li>
        <li>To keep Billket secure: limit repeated sign-in attempts, detect abuse, and investigate problems.</li>
        <li>To answer support and privacy requests.</li>
        <li>To meet legal obligations, such as tax record-keeping and lawful requests from authorities.</li>
      </ul>
      <p>We do not use business data to profile your customers, to advertise, or for any purpose other than providing Billket to your business. We do not send marketing messages.</p>
    </>,
  },
  {
    id: 'basis', title: 'Consent and lawful use', body: <>
      <p>We use your account and sign-in data because you ask us to provide Billket to you; this is your consent for those purposes, given when you create an account. We use business data on your business's instructions. We keep some records because the law requires it (section 9).</p>
      <p>Optional features, such as GST portal sign-in, cloud backups and sign-in with Google, are used only if you turn them on. You can stop using them at any time; doing so stops the processing for that feature but does not undo what was done before. Accepting this policy is not consent to anything not described in it.</p>
      <p>You can withdraw consent to Billket using your data by deleting your account (section 11). Without it we cannot provide the service.</p>
    </>,
  },
  {
    id: 'share', title: 'Who we share it with', body: <>
      <p>We share personal data only with service providers that help us run Billket, only as much as each needs, and never for their own marketing:</p>
      <Table head={['Provider', 'Why', 'What they receive', 'Where']} rows={[
        ['Amazon Web Services (AWS)', 'Hosts Billket’s servers, database, secrets and logs', 'All data stored in Billket', 'Mumbai, India (ap-south-1)'],
        ['2Factor', 'Sends one-time sign-in codes by SMS', 'Your mobile number', 'India'],
        ['Google', 'Sign in with Google (app); Google’s sign-in script on the website', 'Sign-in details; the script receives your browser’s usual request information', 'Google’s global infrastructure'],
        ['Razorpay', 'Takes payments for Billket plans', 'Order amount, plan, your business identifier and name; you give your payment details to Razorpay directly', 'India'],
        ['Sandbox (sandbox.co.in)', 'GSTIN lookup and the link to the government e-invoice and e-way bill systems', 'GSTINs you look up; invoice and e-way bill details; your GST portal login when you use those features', 'India'],
        ['Government GST systems (NIC / GSTN)', 'E-invoice and e-way bill filing you request', 'The invoice and transport details you file', 'India'],
      ]} />
      <p>When you share a bill or reminder through WhatsApp or another app, you send it yourself; that app's own policy applies.</p>
      <p>We may disclose data if the law requires it, for example to a court, tax authority or CERT-In, and only what is required. If Billket's business is transferred, this policy will continue to apply to the data transferred, and we will tell you before anything changes.</p>
    </>,
  },
  {
    id: 'payments', title: 'Payments', body: <>
      <p>Plan payments are made through Razorpay. You enter your card, UPI or bank details on Razorpay's checkout, not in Billket, and Billket does not receive or store them. Billket stores the Razorpay order and payment identifiers, the plan, amount, tax and the time of payment, so we can activate your plan and keep our own accounts. Razorpay's privacy policy applies to the data you give Razorpay: <a href="https://razorpay.com/privacy/" rel="noopener noreferrer">razorpay.com/privacy</a>.</p>
    </>,
  },
  {
    id: 'storage', title: 'Where data is stored and how it is protected', body: <>
      <p>Billket's servers and database run on AWS in Mumbai, India. A working copy of your business data is also kept on each phone signed in to your business and, while you use it, in your web browser. Some service providers in section 6 may process data outside India (for example Google); where they do, their own safeguards and terms apply.</p>
      <p>Safeguards we use today include:</p>
      <ul>
        <li>Encrypted connections (HTTPS) between the apps, the website and our servers; the Android app refuses unencrypted connections.</li>
        <li>Sign-in with one-time codes or Google, limits on repeated attempts, and the ability to sign out every device.</li>
        <li>Each business's data is separated: requests are checked so one business cannot read another's data, and staff can do only what their business allows.</li>
        <li>GST portal passwords are encrypted with AES-256-GCM using a key kept in AWS Secrets Manager. Staff PINs and passwords are stored only as secure hashes.</li>
        <li>Server logs remove passwords, PINs, one-time codes and tokens.</li>
      </ul>
      <p>No system is completely secure. If a breach affects your personal data, we will tell you and the authorities as the law requires (section 14).</p>
    </>,
  },
  {
    id: 'retention', title: 'How long we keep it', body: <>
      <Table head={['Data', 'How long']} rows={[
        ['Account and business data', 'While your account exists. When you delete your account it is erased from Billket’s database straight away.'],
        ['Cloud backups', 'Until you delete them or delete your account.'],
        ['Data on your phone or browser', 'Until you sign out, delete your account in the app, clear the browser tab, or uninstall the app.'],
        ['Billket’s own record of each plan payment', `${PAYMENT_RECORD_RETENTION}, because tax and accounting law requires Billket to keep its own records. Only the order and payment identifiers, plan, amount, dates and, if you gave one, your GSTIN, business name and state are kept.`],
        ['Server logs', `Currently ${SERVER_LOG_RETENTION}.`],
        ['Record that an account was deleted', 'A one-way reference that cannot identify you, the date, and how many businesses were deleted.'],
        ['Removed staff members', 'Staff names and phone numbers stay in their business’s records until the business is deleted; their sign-in PIN is erased when they are removed.'],
      ]} />
      <p>Your business has its own legal duty to keep accounts and GST records (for example for 72 months under section 36 of the CGST Act). Please export your records before you delete your account.</p>
    </>,
  },
  {
    id: 'rights', title: 'Your rights', body: <>
      <p>You can:</p>
      <ul>
        <li><b>See and export your data</b>: your records are always visible in the app and web, and can be exported (More → Data Export &amp; Archive in the app; Import &amp; backup on the web).</li>
        <li><b>Correct it</b>: edit your profile and records at any time, or ask us.</li>
        <li><b>Delete it</b>: delete your account and business data yourself (section 11).</li>
        <li><b>Withdraw consent</b>: turn off optional features, or delete your account.</li>
        <li><b>Nominate someone</b> to exercise your rights if you die or become unable to, by writing to us.</li>
        <li><b>Complain</b> to our Grievance Officer (section 15), and, once it is operating for such complaints, to the Data Protection Board of India.</li>
      </ul>
      <p>We will answer requests within 30 days, or sooner where the law requires. We may need to confirm it is you before acting on a request.</p>
    </>,
  },
  {
    id: 'deletion', title: 'Deleting your account', body: <>
      <p>You can delete your account in the Android app (More → Delete Account &amp; Data) or on this website, without reinstalling the app: <Link to="/account-deletion">billket.com/account-deletion</Link>. That page explains what is deleted, what we must keep, and what happens to an active plan.</p>
    </>,
  },
  {
    id: 'children', title: 'Age', body: <>
      <p>Billket is for businesses. You must be at least {MINIMUM_AGE} years old to create an account. We do not knowingly collect personal data from children; if you believe a child has created an account, contact us and we will delete it.</p>
    </>,
  },
  {
    id: 'cookies', title: 'Cookies and browser storage', body: <>
      <p>The Billket website does not use advertising, analytics or tracking cookies, and does not set cookies of its own. The web app keeps your sign-in in your browser's session storage (cleared when you close the tab) and a few settings, such as your plan and logo, in local storage. The page also loads Google's sign-in script, which may set Google cookies under Google's own policy.</p>
    </>,
  },
  {
    id: 'breaches', title: 'Security incidents', body: <>
      <p>If we become aware of a breach that affects personal data, we will contain it, investigate it, and inform the people affected and the Data Protection Board of India in the manner and time the law requires. We will also report cyber security incidents to CERT-In where its directions require. Please report suspected security problems to <F k="privacyEmail" />.</p>
    </>,
  },
  {
    id: 'contact', title: 'Contact and grievances', body: <>
      <ul>
        <li>Privacy questions and requests: <F k="privacyEmail" /></li>
        <li>Grievance Officer: <F k="grievanceOfficerName" />, <F k="grievanceOfficerEmail" /></li>
        <li>Postal address: <F k="postalAddress" /></li>
      </ul>
      <p>The Grievance Officer will acknowledge your complaint and resolve it within one month.</p>
    </>,
  },
  {
    id: 'changes', title: 'Changes to this policy', body: <>
      <p>We will update this policy when the way Billket handles personal data changes. Each version has a date and version number shown above, and the change history is listed below. For important changes we will tell you in the app or on the website before they take effect.</p>
    </>,
  },
]

export function PrivacyPage() {
  return <LegalDocument id="privacy" sections={sections} summary={<>
    <p>Billket keeps your business's bills and records so you can use them on your phone and the web. We use your data only to run Billket, we do not sell it or use it for advertising, and you can delete your account and data at any time.</p>
  </>} />
}

export default PrivacyPage
