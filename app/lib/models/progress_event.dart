class YtdlProgressEvent {
  final String processId;
  final String phase;
  final double percent;
  final int downloadedBytes;
  final int totalBytes;
  final int totalBytesEstimate;
  final int speedBytesPerSec;
  final int etaSeconds;
  final String message;

  const YtdlProgressEvent({
    required this.processId,
    required this.phase,
    required this.percent,
    required this.downloadedBytes,
    required this.totalBytes,
    required this.totalBytesEstimate,
    required this.speedBytesPerSec,
    required this.etaSeconds,
    required this.message,
  });
}
