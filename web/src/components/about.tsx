import { Mark } from "@/components/mark";

const link = "font-medium text-string underline underline-offset-4 decoration-string/40 hover:decoration-string";

export default function About() {
  return (
    <div id="about" className="grid content-start gap-5 overflow-y-auto px-6 pt-4 pb-[max(2rem,env(safe-area-inset-bottom))] text-[1.0625rem] leading-relaxed">
      <Mark className="h-14 w-fit" />
      <p>Everything runs on this device. Your microphone, your files and the text they produce are never sent anywhere. The connection is only used to load the app and to download the language packs you pick, from huggingface.co.</p>
      <p>Transcripts are kept in this browser until you clear them. Recordings are kept only until you close or reload the page, so save the ones you need.</p>
      <p>Earshot is free software under the GPL-3.0. <a className={link} href="https://github.com/MohammadMRD/earshot" target="_blank" rel="noopener">Source code</a></p>
      <p>Speech recognition is based on <a className={link} href="https://github.com/dkaraush/tinyasr" target="_blank" rel="noopener">tinyasr</a>, free software under the GPL-3.0. <a className={link} href="vendor/LICENSE" target="_blank">Read the license</a> or the <a className={link} href="licenses.txt" target="_blank">licenses of the other parts</a>.</p>
    </div>
  );
}
