import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './styles.css'
import './workspace.css'
import './mobile.css'
import App from './App.tsx'
import { AppErrorBoundary } from './components/AppErrorBoundary'
import { initMonitoring } from './lib/monitoring'
import { siteRedirect } from './lib/sites'

// A page opened on the wrong address (the dashboard on www, docs on app) moves before anything shows.
const elsewhere = siteRedirect(window.location.href)
if (elsewhere) window.location.replace(elsewhere)
else initMonitoring()

if (!elsewhere) createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AppErrorBoundary>
      <App />
    </AppErrorBoundary>
  </StrictMode>,
)
