import { Mark } from "@/components/mark";

const link = "font-medium text-string underline underline-offset-4 decoration-string/40 hover:decoration-string";

export function About() {
  return (
    <div id="about" className="grid gap-4 leading-relaxed">
      <Mark className="h-12 w-fit" />
      <p>Audio, files and text stay on this device. Language packs you choose come from huggingface.co.</p>
      <p>Transcripts are kept in this browser until you delete them. Recordings are gone when you close or reload the page, so save the ones you need.</p>
      <p>Speech recognition is based on <a className={link} href="https://github.com/dkaraush/tinyasr" target="_blank" rel="noopener">tinyasr</a>. Earshot is free software under the <a className={link} href="vendor/LICENSE" target="_blank">GPL-3.0</a>: <a className={link} href="https://github.com/MohammadMRD/earshot" target="_blank" rel="noopener">source code</a>, <a className={link} href="licenses.txt" target="_blank">licenses of the other parts</a>.</p>
    </div>
  );
}
