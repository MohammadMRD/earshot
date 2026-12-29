// Device rate to 16 kHz, with upstream's three-tap smoothing and linear interpolation.
class Mic extends AudioWorkletProcessor {
  constructor() {
    super();
    this.ratio = sampleRate / 16000;
    this.phase = this.previous = this.filtered = 0;
    this.chunk = [];
    this.port.onmessage = () => {
      this.finished = true;
      this.flush();
      this.port.postMessage("flushed");
    };
  }

  flush() {
    if (!this.chunk.length) return;
    const data = Float32Array.from(this.chunk);
    this.chunk = [];
    this.port.postMessage(data, [data.buffer]);
  }

  process(inputs) {
    if (this.finished) return false;
    const input = inputs[0][0];
    if (!input) return true;
    const n = input.length;
    const samples = new Float32Array(n);
    for (let i = 0; i < n; i++) {
      const left = input[i - 1] ?? this.previous;
      const right = input[i + 1] ?? input[i];
      samples[i] = this.ratio >= 2 ? (left + input[i] + right) / 3 : input[i];
    }
    while (this.phase < n - 1) {
      const i = Math.floor(this.phase);
      const a = i < 0 ? this.filtered : samples[i];
      this.chunk.push(a + (samples[i + 1] - a) * (this.phase - i));
      this.phase += this.ratio;
    }
    this.phase -= n;
    this.previous = input[n - 1];
    this.filtered = samples[n - 1];
    if (this.chunk.length >= 640) this.flush();
    return true;
  }
}
registerProcessor("p", Mic);
