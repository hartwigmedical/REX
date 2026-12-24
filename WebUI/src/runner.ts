import { surface } from './render.js';

/**
 * Progress along the bottom left, as desktop REX's RunnerIndicator: a runner heading for a spinning helix.
 *
 * Work here has no honest percentage, so the runner loops rather than pretending to measure. He runs laps from when
 * work begins until it ends, the helix turns while anything is running, and the time beside him says how long that
 * has been. Idle, he waits dim at the start line and nothing is redrawn.
 */
export class Runner {
  private static readonly width = 136;
  private static readonly height = 26;
  private started: number | null = null;
  private frame = 0;
  private drawn = 0;
  private readonly still = matchMedia('(prefers-reduced-motion: reduce)');

  constructor(private readonly canvas: HTMLCanvasElement, private readonly elapsed: HTMLElement, private readonly holder: HTMLElement) {
    this.still.addEventListener('change', () => this.draw(performance.now()));
  }

  /** Work that starts while he is already running does not restart his lap. */
  set(busy: boolean, jobs: number) {
    this.holder.title = busy ? `${jobs} running` : 'Idle';
    this.holder.setAttribute('aria-label', busy ? `Working, ${jobs} jobs` : 'Idle');
    if (busy && this.started === null) { this.started = performance.now(); this.loop(); }
    if (!busy && this.started !== null) { this.started = null; cancelAnimationFrame(this.frame); this.frame = 0; this.draw(performance.now()); }
  }

  /** Drawn again for a new theme or a new scale. */
  redraw() { if (this.started === null) this.draw(performance.now()); }

  // Thirty frames a second, as the desktop's timeline; under Reduce Motion once a second, for the time alone.
  private loop = () => {
    if (this.started === null) return;
    const now = performance.now();
    if (now - this.drawn >= (this.still.matches ? 1000 : 1000 / 30)) this.draw(now);
    this.frame = requestAnimationFrame(this.loop);
  };

  private draw(now: number) {
    this.drawn = now;
    const width = Runner.width, height = Runner.height, ctx = surface(this.canvas, width, height);
    const style = getComputedStyle(this.canvas), ink = style.getPropertyValue('--text').trim(), dim = style.getPropertyValue('--dim').trim(), grid = style.getPropertyValue('--grid').trim();
    ctx.clearRect(0, 0, width, height);
    const ground = height - 6, helixWidth = 15, laneEnd = width - helixWidth - 4, time = now / 1000;
    // The track and the finish are always drawn: an indicator that disappears when idle just looks broken.
    ctx.strokeStyle = grid; ctx.lineWidth = 1;
    ctx.beginPath(); ctx.moveTo(0, ground); ctx.lineTo(laneEnd, ground); ctx.stroke();
    this.elapsed.textContent = this.started === null ? '' : elapsedLabel((now - this.started) / 1000);
    // Idle, so he waits at the start line rather than running on the spot.
    if (this.started === null) {
      runner(ctx, 8, ground, time, dim, 1, false);
      helix(ctx, width - helixWidth, helixWidth, 2, ground, time, dim, false);
      return;
    }
    // Reduce Motion keeps that work is under way and loses the laps: he stands at the start in ink, and the helix holds still.
    if (this.still.matches) {
      runner(ctx, 8, ground, 0, ink, 1, false);
      helix(ctx, width - helixWidth, helixWidth, 2, ground, 0, ink, false);
      return;
    }
    // Laps for as long as the work lasts, fading out at the finish and back in at the start so a new lap does not jump.
    const lap = 2, progress = (((now - this.started) / 1000) % lap) / lap, fade = Math.min(1, Math.min(progress, 1 - progress) * 8);
    const x = 8 + (laneEnd - 16) * progress;
    runner(ctx, x, ground, time, ink, fade, true);
    // Dust behind him, which is what sells the motion at this size.
    ctx.fillStyle = ink;
    for (let step = 1; step <= 3; step++) {
      const trail = x - step * 5;
      if (trail <= 2) continue;
      ctx.globalAlpha = 0.3 * fade / step;
      ctx.beginPath(); ctx.ellipse(trail + 1.2, ground - 0.8, 1.2, 0.7, 0, 0, 2 * Math.PI); ctx.fill();
    }
    ctx.globalAlpha = 1;
    helix(ctx, width - helixWidth, helixWidth, 2, ground, time, ink, true);
  }
}

/** How long the current spell has been running: the runner's pace is fixed, so on its own it cannot say whether a job is quick or stuck. */
export function elapsedLabel(seconds: number) {
  if (seconds < 1.5) return '';
  return seconds < 60 ? `${seconds.toFixed(0)}s` : `${Math.floor(seconds / 60)}m ${String(Math.floor(seconds % 60)).padStart(2, '0')}s`;
}

/** A stick runner, limbs swinging out of phase with each other; standing, he breathes rather than freezing. */
function runner(ctx: CanvasRenderingContext2D, x: number, ground: number, time: number, colour: string, alpha: number, running: boolean) {
  const gait = running ? Math.sin(time * 11) : Math.sin(time * 1.6) * 0.16, bob = running ? Math.abs(Math.sin(time * 11)) * 1.2 : Math.abs(Math.sin(time * 1.6)) * 0.35;
  const hip = { x, y: ground - 8.5 - bob }, shoulder = { x: x + 0.6, y: hip.y - 5.5 }, head = { x: shoulder.x + 1.2, y: shoulder.y - 3.2 };
  ctx.globalAlpha = alpha; ctx.strokeStyle = colour; ctx.fillStyle = colour; ctx.lineWidth = 1.6; ctx.lineCap = 'round'; ctx.lineJoin = 'round';
  ctx.beginPath();
  ctx.moveTo(hip.x, hip.y); ctx.lineTo(shoulder.x, shoulder.y);
  // Legs, opposed; arms, opposed to the legs.
  ctx.moveTo(hip.x, hip.y); ctx.lineTo(hip.x + 4 * gait, ground - bob);
  ctx.moveTo(hip.x, hip.y); ctx.lineTo(hip.x - 4 * gait, ground - bob);
  ctx.moveTo(shoulder.x, shoulder.y); ctx.lineTo(shoulder.x - 3.6 * gait, shoulder.y + 3.4);
  ctx.moveTo(shoulder.x, shoulder.y); ctx.lineTo(shoulder.x + 3.6 * gait, shoulder.y + 2.8);
  ctx.stroke();
  ctx.beginPath(); ctx.arc(head.x, head.y, 2.1, 0, 2 * Math.PI); ctx.fill();
  ctx.globalAlpha = 1;
}

/** A double helix at the finish, two sine strands a half turn apart with rungs that narrow as the strands cross, which reads as rotation. */
function helix(ctx: CanvasRenderingContext2D, x: number, width: number, top: number, bottom: number, time: number, colour: string, spinning: boolean) {
  const turns = 1.6, steps = 26, height = bottom - top, spin = spinning ? time * 3.4 : 0, centre = x + width / 2, radius = width / 2 - 0.6;
  const point = (fraction: number, offset: number) => {
    const angle = fraction * turns * 2 * Math.PI + spin + offset;
    return { x: centre + radius * Math.sin(angle), y: top + height * fraction };
  };
  ctx.strokeStyle = colour; ctx.lineWidth = 1.2; ctx.lineCap = 'round';
  for (const [offset, shade] of [[0, 1], [Math.PI, 0.55]]) {
    ctx.globalAlpha = shade; ctx.beginPath();
    for (let step = 0; step <= steps; step++) { const at = point(step / steps, offset); if (step === 0) ctx.moveTo(at.x, at.y); else ctx.lineTo(at.x, at.y); }
    ctx.stroke();
  }
  // Rungs, skipped where the strands overlap so they do not smear.
  ctx.globalAlpha = 0.42; ctx.lineWidth = 0.9; ctx.beginPath();
  for (let step = 2; step < steps - 1; step += 4) {
    const left = point(step / steps, 0), right = point(step / steps, Math.PI);
    if (Math.abs(left.x - right.x) <= 1.5) continue;
    ctx.moveTo(left.x, left.y); ctx.lineTo(right.x, right.y);
  }
  ctx.stroke(); ctx.globalAlpha = 1;
}
