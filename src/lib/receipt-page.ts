import { getDocument, GlobalWorkerOptions } from 'pdfjs-dist';
import worker from 'pdfjs-dist/build/pdf.worker.min.mjs?url';
import { compressImage } from './images';

export async function pdfReceipt(file: File) {
  GlobalWorkerOptions.workerSrc = worker;
  const task = getDocument({
    data: new Uint8Array(await file.arrayBuffer()),
    useWasm: false,
    disableAutoFetch: true,
    disableStream: true,
    maxImageSize: 20_000_000,
    stopAtErrors: true,
  });
  try {
    const doc = await task.promise;
    if (doc.numPages !== 1) throw Error();
    const page = await doc.getPage(1);
    const original = page.getViewport({ scale: 1 });
    const viewport = page.getViewport({ scale: 1600 / Math.max(original.width, original.height) });
    if (!(Math.min(viewport.width, viewport.height) >= 100)) throw Error();
    const canvas = document.createElement('canvas');
    canvas.width = Math.ceil(viewport.width);
    canvas.height = Math.ceil(viewport.height);
    await page.render({ canvas, viewport }).promise;
    const blob = await new Promise<Blob>((resolve, reject) =>
      canvas.toBlob((b) => (b ? resolve(b) : reject())),
    );
    return await compressImage(blob, 1600, 0.88);
  } catch {
    throw new Error('Use a clear screenshot or an unlocked single-page PDF showing only this transaction.');
  } finally {
    await task.destroy();
  }
}
