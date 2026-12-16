/// Measured edge-Y PSNR (dB) of moving text, used by `AdaptiveFPSBeforeRasterTests`.
///
/// Source: `tools/research/encoder-quality/run-fps-raster.sh` (branch `research/encoder-quality-bench`).
/// Base M2, HEVC low-latency rate control (rtvc). The value is the mean of the bench's scroll and drag
/// scenes: a code and documentation desktop at 2560x1600, compared with the source at full size. 30 fps
/// encodes show every second source frame, so the text moves at the same speed. The target bitrate is
/// the encoder's AverageBitRate.
///
/// Values above 6 Mbit/s are not measured. The estimator caps them at the 6 Mbit/s value, so the table
/// says nothing about the top of the ladder, where both orders already run at full raster.
enum TextQualityData {
    static let table: [Double: [Int: [(Double, Double)]]] = [
        1.0: [
            60: [(3, 29.91), (4, 33.56), (6, 34.88)],
            30: [(3, 30.01), (4, 33.62), (6, 37.94)],
        ],
        0.875: [
            60: [(3, 22.45), (4, 22.15), (6, 22.81)],
            30: [(3, 23.00), (4, 23.28), (6, 23.69)],
        ],
        0.75: [
            60: [(3, 20.55), (4, 20.89), (6, 21.25)],
        ],
    ]
}
