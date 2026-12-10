import { StrictMode } from 'react'
import { createRoot } from 'react-dom/client'
import './styles.css'
import './workspace.css'
import './mobile.css'
import App from './App.tsx'
import { AppErrorBoundary } from './components/AppErrorBoundary'
import { initMonitoring } from './lib/monitoring'

initMonitoring()

createRoot(document.getElementById('root')!).render(
  <StrictMode>
    <AppErrorBoundary>
      <App />
    </AppErrorBoundary>
  </StrictMode>,
)
