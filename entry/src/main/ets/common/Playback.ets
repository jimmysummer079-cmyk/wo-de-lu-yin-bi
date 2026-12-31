// 录音播放纯逻辑：标记点、倍速档位、进度钳制、暂停累计时长。
// 无 Kit 依赖，可单测；平台播放/录制在 model/AudioPlayer、model/PhoneRecorder。

export const PLAYBACK_SPEEDS: number[] = [0.75, 1, 1.25, 1.5, 2];

// 标记点归一化：只保留有限非负数，排序去重（1 秒内视为同一点），
// 时长已知时丢弃超出时长的点。旧记录无标记字段时传空数组。
export function normalizeMarkers(markers: number[] | undefined, durationMs: number): number[] {
  if (!markers) {
    return [];
  }
  const sorted = markers
    .filter((value: number) => isFinite(value) && value >= 0 && (durationMs <= 0 || value <= durationMs))
    .map((value: number) => Math.round(value))
    .sort((left: number, right: number) => left - right);
  const result: number[] = [];
  for (let index = 0; index < sorted.length; index++) {
    if (result.length === 0 || sorted[index] - result[result.length - 1] >= 1000) {
      result.push(sorted[index]);
    }
  }
  return result;
}

export function addMarker(markers: number[], positionMs: number, durationMs: number): number[] {
  return normalizeMarkers(markers.concat([positionMs]), durationMs);
}

export function nextSpeed(current: number): number {
  for (let index = 0; index < PLAYBACK_SPEEDS.length; index++) {
    if (PLAYBACK_SPEEDS[index] > current + 0.001) {
      return PLAYBACK_SPEEDS[index];
    }
  }
  return PLAYBACK_SPEEDS[0];
}

export function speedLabel(speed: number): string {
  return speed === 1 ? '1.0x' : `${speed}x`;
}

// 进度拖动/跳转钳制到 [0, duration]；时长未知（0）时只钳下限。
export function clampSeek(positionMs: number, durationMs: number): number {
  if (!isFinite(positionMs) || positionMs < 0) {
    return 0;
  }
  if (durationMs > 0 && positionMs > durationMs) {
    return durationMs;
  }
  return Math.round(positionMs);
}

// 暂停累计时长：已累计 + 当前段（暂停时当前段不计）。
export function accumulatedElapsedMs(accumulatedMs: number, segmentStartedAt: number,
  nowMs: number, paused: boolean): number {
  if (paused || segmentStartedAt <= 0) {
    return Math.max(0, accumulatedMs);
  }
  return Math.max(0, accumulatedMs + nowMs - segmentStartedAt);
}
