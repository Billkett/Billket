# Web authentication parity

The React app uses the existing Fastify authentication contracts and stores its session in tab-scoped `sessionStorage`. It does not create a separate identity store or fabricate offline accounts.

| Flutter flow | Web implementation | API contract |
| --- | --- | --- |
| Owner login and signup | Same 10-digit Indian mobile number + OTP path for both tabs. New phone accounts are auto-registered by the backend. Change number and 30-second resend controls are available. The browser allows the backend's fixed reviewer test number only; test-mode responses for all other numbers remain blocked. | `POST /api/v1/auth/phone/otp`, `POST /api/v1/auth/phone/verify` |
| First-time business setup | Placeholder business accounts are routed to onboarding. The form supports GSTIN lookup/autofill, business and proprietor names, address, city, PIN code, state, industry, invoice prefix, GST registration, and authenticated creation/update of the shared backend business. | `GET /api/v1/gst/lookup/:gstin`, `POST /api/v1/businesses` |
| Staff / Employee | Phone then 4-digit PIN; the session retains staff role and permission metadata. This is the cloud sign-in flow suitable for a new device. | `POST /api/v1/auth/staff/login` |

Email/password and Google authentication are intentionally not shown in the web login UI to match the Flutter login screen. The backend may still support those contracts for other clients.

Protected API requests attach the bearer token, platform header, and selected business ID. A 401 on a protected request attempts the backend refresh endpoint once and retries once; if refresh fails, the session is cleared by the API client.

## Real OTP provider

The backend's production OTP provider is 2Factor.in. The provider key is server-side configuration (`TWOFACTOR_API_KEY`); it must never be placed in the Vite client environment. The backend returns an error if the key is missing. The web UI accepts `isTestMode` only for the designated reviewer phone above.

The repository's backend and Flutter app use a dedicated Play Store reviewer number (`9999999999`) with a fixed test OTP (`123456`, with `1234` also accepted). Web now mirrors that exception and relies on the backend's seeded reviewer business. This is temporary and must be removed from Flutter, backend, and web together when the client no longer needs it. For every other number the normal 2Factor SMS verification path remains required. The supplied credential document says the 2Factor key was found in old Git history and must be rotated. AWS confirms the documented EC2 host is running, but it is not registered with Systems Manager; no matching 2Factor parameter or Secrets Manager secret is present. The live `backend/.env` has not been inspected, so live SMS delivery remains unverified. Do not claim live OTP verification until a rotated key is installed server-side and a real recipient completes an OTP round trip.

## Staff flow boundary

Flutter can check staff stored in its local SQLite database and support same-device offline PIN login. The web client uses the backend phone-plus-PIN endpoint because no safe public staff-lookup API exists. It does not reveal staff identity before PIN verification and cannot perform local offline staff login.

## Development transport

The current local web setup may opt into HTTP for development. Production login and business data must use HTTPS. No HTTP connection warning is shown in the login UI.
