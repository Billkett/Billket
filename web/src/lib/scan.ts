type Detector = { detect: (source: HTMLVideoElement) => Promise<{ rawValue: string }[]> }
type DetectorClass = new (options?: { formats?: string[] }) => Detector
/** The browser's barcode reader, where it exists (Chrome on Android, macOS and ChromeOS). */
export const DetectorApi = (globalThis as { BarcodeDetector?: DetectorClass }).BarcodeDetector
export const cameraScanSupported = () => !!DetectorApi && !!navigator.mediaDevices?.getUserMedia
