import { Component, type ErrorInfo, type ReactNode } from 'react'
import { monitoringEnabled, reportError } from '../lib/monitoring'
import { StatusScreen } from './StatusScreen'

/** Shows a friendly "something went wrong" screen instead of a blank page, and reports the crash. */
export class AppErrorBoundary extends Component<{ children: ReactNode }, { failed: boolean }> {
  state = { failed: false }
  static getDerivedStateFromError() { return { failed: true } }
  componentDidCatch(error: Error, info: ErrorInfo) { reportError(error, { where: 'react', component: (info.componentStack ?? '').trim().split('\n')[0]?.trim().slice(0, 120) ?? '' }) }
  render() {
    if (!this.state.failed) return this.props.children
    return <div role="alert">
      <StatusScreen
        art="error"
        eyebrow="Unexpected error"
        title="Something went wrong"
        actions={<><button type="button" className="ss-btn" onClick={() => window.location.reload()}>Reload the page</button><a className="ss-btn ss-btn-quiet" href="/">Go to the start</a></>}
        footer={<p className="ss-note">Everything you had already saved is safe on Billket’s servers. Anything not yet saved on this page may need to be entered again. If this keeps happening, contact Billket support.</p>}
      >
        <p>This page hit a problem we didn’t expect.{monitoringEnabled ? ' We’ve been told about it automatically.' : ' Reloading usually fixes it.'}</p>
      </StatusScreen>
    </div>
  }
}
