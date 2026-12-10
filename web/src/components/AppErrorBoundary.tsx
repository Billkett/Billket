import { Component, type ErrorInfo, type ReactNode } from 'react'
import { reportError } from '../lib/monitoring'

/** Shows a friendly "something went wrong" screen instead of a blank page, and reports the crash. */
export class AppErrorBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  componentDidCatch(error: Error, info: ErrorInfo) { reportError(error, { where: 'react', component: (info.componentStack ?? '').trim().split('\n')[0]?.trim().slice(0, 120) ?? '' }) }
  render() {
    if (!this.state.failed) return this.props.children
    return <main className="app-crash" role="alert">
      <div>
        <h1>Something went wrong</h1>
        <p>This page hit an error. Your saved data is safe. Reload to continue; if it keeps happening, contact Billket support.</p>
        <button className="primary-button" onClick={() => window.location.reload()}>Reload</button>
      </div>
    </main>
  }
}
