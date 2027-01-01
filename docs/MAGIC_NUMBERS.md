# Magic Number Registry (AST Enforced)

Every non-trivial numeric literal in `macos/Sources/` and `ios/JustRemoteiOS/` must be
registered here with `status = verified` and a concrete verification basis.
`make test` runs `scripts/ast_audit.py --check` and **fails** if any magic number is
unregistered, unverified, missing a basis, or stale.

- Total registered entries: **1022** (`verified`: **1022**, `unverified`: **0**)

| File | AST Scope | Value | Status | Verification Basis |
| :--- | :--- | :--- | :--- | :--- |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames` | `0xF0` | `verified` | ISO 14496-3 ADTS 12-bit syncword 0xFFF low nibble mask on byte 1 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames` | `0xFF` | `verified` | ISO 14496-3 ADTS 12-bit syncword 0xFFF high byte check on byte 0 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames` | `7` | `verified` | ISO 14496-3 minimum ADTS header size (7 bytes when CRC absent) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.channels` | `0x01` | `verified` | ISO 14496-3 ADTS channel_configuration MSB bit 0 mask in byte 2 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.channels` | `0x03` | `verified` | ISO 14496-3 ADTS channel_configuration low 2-bit mask in byte 3 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.channels` | `3` | `verified` | ISO 14496-3 ADTS header byte 3 offset for channel_configuration low bits |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.channels` | `6` | `verified` | ISO 14496-3 ADTS byte 3 right-shift 6 extracting channel_configuration bits 6-7 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.frameLength` | `0x03` | `verified` | ISO 14496-3 ADTS 13-bit aac_frame_length top 2-bit mask in byte 3 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.frameLength` | `11` | `verified` | ISO 14496-3 ADTS aac_frame_length shift 11 placing top 2 bits at bits 11-12 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.frameLength` | `3` | `verified` | ISO 14496-3 ADTS byte 3 offset and shift 3 placing byte 4 at bits 3-10 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.frameLength` | `4` | `verified` | ISO 14496-3 ADTS byte 4 offset holding middle 8 bits of aac_frame_length |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.frameLength` | `5` | `verified` | ISO 14496-3 ADTS byte 5 offset and right-shift 5 for low 3 bits of frame length |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.headerLen` | `0x01` | `verified` | ISO 14496-3 ADTS protection_absent flag bit 0 in byte 1 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.headerLen` | `7` | `verified` | ISO 14496-3 ADTS header length 7 bytes when protection_absent=1 (no CRC) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.headerLen` | `9` | `verified` | ISO 14496-3 ADTS header length 9 bytes when protection_absent=0 (with 16-bit CRC) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.sampleRate` | `48000` | `verified` | 48 kHz fallback sample rate matching macOS system audio if ADTS srIndex out of range |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.parseFrames.srIndex` | `0x0F` | `verified` | ISO 14496-3 ADTS 4-bit sampling_frequency_index mask after byte 2 >> 2 |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `11025` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 10 (11025 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `12000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 9 (12000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `16000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 8 (16000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `22050` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 7 (22050 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `24000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 6 (24000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `32000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 5 (32000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `44100` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 4 (44100 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `48000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 3 (48000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `64000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 2 (64000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `7350` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 12 (7350 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `8000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 11 (8000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `88200` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 1 (88200 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `ADTSFrameParser.sampleRateTable` | `96000` | `verified` | ISO 14496-3 Table 1.18 MPEG-4 sampling frequency index 0 (96000 Hz) |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `AudioPlayer.configureAudioSessionLocked` | `0.01` | `verified` | AVAudioSession preferredIOBufferDuration 10 ms for low-latency audio playback |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `AudioPlayer.currentSampleRate` | `48000` | `verified` | Default 48 kHz AAC/PCM graph sample rate matching macOS host audio capture |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `AudioPlayer.maxScheduledBuffers` | `6` | `verified` | Max 6 queued AAC buffers (~128 ms at 48 kHz) before dropping stale audio |
| `ios/JustRemoteiOS/Core/AudioPlayer.swift` | `AudioPlayer.start` | `48000` | `verified` | Initial 48 kHz sample rate passed to startLocked before first ADTS frame |
| `ios/JustRemoteiOS/Core/BonjourBrowser.swift` | `BonjourBrowser` | `0.8` | `verified` | 0.8 s URLSession request timeout for fast LAN /api/ping Bonjour verification |
| `ios/JustRemoteiOS/Core/BonjourBrowser.swift` | `BonjourBrowser` | `1.2` | `verified` | 1.2 s URLSession resource timeout bounding LAN Bonjour /api/ping handshake |
| `ios/JustRemoteiOS/Core/BonjourBrowser.swift` | `BonjourBrowser.verifyPing` | `0.8` | `verified` | 0.8 s per-request timeout on /api/ping matching BonjourBrowser pingSession |
| `ios/JustRemoteiOS/Core/BonjourBrowser.swift` | `BonjourBrowser.verifyPing` | `200` | `verified` | HTTP 200 OK status code required for valid /api/ping host verification |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.buildSinglePassSampleBuffer` | `4` | `verified` | 4-byte big-endian AVCC/HVCC NALU length prefix for CoreMedia CMSampleBuffer |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `0x1F` | `verified` | ITU-T H.264 5-bit nal_unit_type mask (headerByte & 0x1F) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `0x3F` | `verified` | ITU-T H.265 HEVC 6-bit nal_unit_type mask ((headerByte >> 1) & 0x3F) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `12` | `verified` | ITU-T H.264 NALU type 12 (Filler Data) upper bound of skipped non-VCL range 9..12 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `15` | `verified` | ITU-T H.265 HEVC non-IRAP VCL slice NALU upper bound (types 0..15) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `16` | `verified` | ITU-T H.265 HEVC IRAP random-access VCL NALU lower bound (BLA_W_LP = 16) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `21` | `verified` | ITU-T H.265 HEVC IRAP random-access VCL NALU upper bound (CRA_NUT = 21) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `22` | `verified` | ITU-T H.265 HEVC reserved VCL NALU range lower bound (types 22..31) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `31` | `verified` | ITU-T H.265 HEVC VCL NALU upper bound (types 0..31 per H.265 Table 7-1) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `32` | `verified` | ITU-T H.265 HEVC VPS NALU type (VPS_NUT = 32) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `33` | `verified` | ITU-T H.265 HEVC SPS NALU type (SPS_NUT = 33) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `34` | `verified` | ITU-T H.265 HEVC PPS NALU type (PPS_NUT = 34) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `35` | `verified` | ITU-T H.265 HEVC AUD NALU type 35 lower bound of skipped non-VCL range 35..38 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `38` | `verified` | ITU-T H.265 HEVC FD_NUT type 38 upper bound of skipped non-VCL range 35..38 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `4` | `verified` | H.264 min Annex-B bytes (4), non-IDR VCL upper type (1..4), and 4-byte AVCC prefix |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `5` | `verified` | HEVC min Annex-B bytes (3+2) and ITU-T H.264 IDR slice NALU type 5 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `7` | `verified` | ITU-T H.264 SPS NALU type (NAL_SPS = 7) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `8` | `verified` | ITU-T H.264 PPS NALU type (NAL_PPS = 8) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.createSampleBuffer` | `9` | `verified` | ITU-T H.264 AUD NALU type 9 lower bound of skipped non-VCL range 9..12 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `0x66` | `verified` | QOI spec 4-byte magic byte 3 ASCII 'f' (0x66 in 'qoif') |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `0x69` | `verified` | QOI spec 4-byte magic byte 2 ASCII 'i' (0x69 in 'qoif') |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `0x6F` | `verified` | QOI spec 4-byte magic byte 1 ASCII 'o' (0x6F in 'qoif') |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `0x71` | `verified` | QOI spec 4-byte magic byte 0 ASCII 'q' (0x71 in 'qoif') |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `16384` | `verified` | Max 16384 px QOI width/height guard matching GPU/CGImage texture limit |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `22` | `verified` | QOI spec minimum file size: 14-byte header + 8-byte end marker = 22 bytes |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `3` | `verified` | QOI spec valid RGB channel count (channels == 3) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `32` | `verified` | CGImage bitsPerPixel = 32 for 8-bit RGBA8888 decoded QOI bitmap |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `4` | `verified` | QOI spec RGBA channel count (4) and 4 bytes per pixel for bytesPerRow |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI` | `8` | `verified` | CGImage bitsPerComponent = 8 for 8-bit per channel RGBA bitmap |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.byteCount` | `4` | `verified` | 4 bytes per pixel (RGBA8888) when computing QOI output buffer byteCount |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.channels` | `12` | `verified` | QOI spec 14-byte header offset 12 storing channel count (3 or 4) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.channels` | `13` | `verified` | QOI spec 14-byte header offset 13 storing colorspace (0=sRGB, 1=linear) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.chunksEnd` | `8` | `verified` | QOI spec 8-byte end-of-stream marker length (seven 0x00 bytes + 0x01) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x00` | `verified` | QOI spec QOI_OP_INDEX 2-bit chunk tag (0b00xxxxxx) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x03` | `verified` | QOI spec QOI_OP_DIFF 2-bit channel delta mask (values 0..3 biased by -2) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x0F` | `verified` | QOI spec QOI_OP_LUMA 4-bit dr-dg/db-dg mask (values 0..15 biased by -8) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x3F` | `verified` | QOI spec QOI_OP_RUN 6-bit run-length payload mask (b1 & 0x3F) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x40` | `verified` | QOI spec QOI_OP_DIFF 2-bit chunk tag (0b01xxxxxx) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0x80` | `verified` | QOI spec QOI_OP_LUMA 2-bit chunk tag (0b10xxxxxx) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0xC0` | `verified` | QOI spec 2-bit chunk opcode mask (b1 & 0xC0) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0xFE` | `verified` | QOI spec 8-bit QOI_OP_RGB opcode tag (followed by 3 RGB bytes) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `0xFF` | `verified` | QOI spec 8-bit QOI_OP_RGBA opcode tag (followed by 4 RGBA bytes) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `3` | `verified` | QOI_OP_RGB 3-byte payload length and RGBA alpha channel offset 3 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `4` | `verified` | QOI_OP_RGBA 4-byte payload, 4-bit nibble shift, and 4-byte RGBA pixel stride |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok` | `8` | `verified` | QOI spec QOI_OP_LUMA dr-dg/db-dg bias (-8 for range -8..7) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `11` | `verified` | QOI spec running index hash weight 11 for alpha channel |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `3` | `verified` | QOI spec running index hash weight 3 for red channel |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `4` | `verified` | 4-byte RGBA stride multiplying QOI 64-slot color table index |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `5` | `verified` | QOI spec running index hash weight 5 for green channel |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `63` | `verified` | QOI spec modulo-64 bitmask (& 63) for 64-entry color index table |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.h` | `7` | `verified` | QOI spec running index hash weight 7 for blue channel |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.idx` | `0x3F` | `verified` | QOI spec QOI_OP_INDEX 6-bit index mask selecting slot 0..63 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.idx` | `4` | `verified` | 4-byte RGBA stride per slot in flat QOI index byte array |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.index` | `4` | `verified` | 4 RGBA bytes per slot in QOI 64-entry running pixel array |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.index` | `64` | `verified` | QOI spec 64-entry running pixel color hash table size |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.r` | `255` | `verified` | QOI spec initial pixel alpha value a=255 (r=0, g=0, b=0, a=255) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.run` | `14` | `verified` | QOI spec 14-byte header size (first chunk byte starts at pos=14) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.vg` | `0x3F` | `verified` | QOI spec QOI_OP_LUMA 6-bit green delta mask (b1 & 0x3F) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.ok.vg` | `32` | `verified` | QOI spec QOI_OP_LUMA green delta bias (-32 for range -32..31) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.width` | `4` | `verified` | QOI spec header byte offset 4 for big-endian UInt32 image width |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOI.width` | `8` | `verified` | QOI spec header byte offset 8 for big-endian UInt32 image height |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOILZFSE` | `22` | `verified` | Minimum valid uncompressed QOI length (14-byte header + 8-byte end marker) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOILZFSE` | `4` | `verified` | 4-byte big-endian uncompressed QOI length prefix in qoiLzfse wire payload |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.decodeQOILZFSE.decodedLen` | `4` | `verified` | Skip 4-byte uncompressed length header when passing LZFSE body to decoder |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.makeH264FormatDescription.status` | `4` | `verified` | CoreMedia nalUnitHeaderLength=4 for 4-byte AVCC length-prefixed H.264 NALUs |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.makeHEVCFormatDescription` | `3` | `verified` | HEVC requires at least 3 parameter sets (VPS, SPS, PPS) for format description |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.makeHEVCFormatDescription.status` | `4` | `verified` | CoreMedia nalUnitHeaderLength=4 for 4-byte HVCC length-prefixed HEVC NALUs |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.maxQOIBytes` | `64000000` | `verified` | 64 MB allocation cap (~16 MP RGBA8888) preventing OOM on malformed QOI frames |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.readBE32` | `16` | `verified` | Big-endian UInt32 byte 1 left-shift 16 bits |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.readBE32` | `24` | `verified` | Big-endian UInt32 byte 0 left-shift 24 bits |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.readBE32` | `3` | `verified` | Big-endian UInt32 LSB byte offset +3 |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.readBE32` | `8` | `verified` | Big-endian UInt32 byte 2 left-shift 8 bits |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.scanAnnexBNALURanges` | `4` | `verified` | Minimum Annex-B byte length (3-byte start code + 1-byte NALU header) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.scanAnnexBNALURanges` | `6` | `verified` | Preallocate capacity 6 for typical IDR NALU count (VPS/SPS/PPS/SEI/slice) |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.scanAnnexBNALURanges.step` | `3` | `verified` | ITU-T Annex-B 3-byte start code prefix 0x000001 length |
| `ios/JustRemoteiOS/Core/HardwareVideoDecoder.swift` | `HardwareVideoDecoder.scanAnnexBNALURanges.step` | `4` | `verified` | ITU-T Annex-B 4-byte start code prefix 0x00000001 length |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `CapsuleLayoutConfig.maxCollapsedCount` | `4` | `verified` | Max 4 pinned actions in collapsed Edge Capsule keeping sliver compact on screen |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `PairingURLParser.isTailscaleHost` | `100` | `verified` | RFC 6598 CGNAT first octet 100 (100.64.0.0/10) used by Tailscale IPv4 |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `PairingURLParser.isTailscaleHost` | `127` | `verified` | RFC 6598 CGNAT second octet upper bound 127 (100.64.0.0/10) for Tailscale |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `PairingURLParser.isTailscaleHost` | `4` | `verified` | IPv4 dotted-quad octet count (4 parts) when checking Tailscale CGNAT range |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `PairingURLParser.isTailscaleHost` | `64` | `verified` | RFC 6598 CGNAT second octet lower bound 64 (100.64.0.0/10) for Tailscale |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `SavedMacHost.maxPreferredZoomScale` | `4.0` | `verified` | Upper 4.0x clamp on saved per-host canvas zoom matching max pinch zoom |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `SavedMacHost.minPreferredZoomScale` | `1.05` | `verified` | 1.05x deadzone above 1.0x so minor pinch jitter is not saved as custom zoom |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `SavedMacHost.normalizeBaseURL` | `5` | `verified` | Character length 5 of 'ws://' prefix stripped when normalizing to 'http://' |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `SavedMacHost.normalizeBaseURL` | `6` | `verified` | Character length 6 of 'wss://' prefix stripped when normalizing to 'https://' |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `UserPreferences` | `0.4` | `verified` | Lower clamp 0.4x for trackpadSensitivity matching UI slider minimum |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `UserPreferences` | `1.25` | `verified` | Default 1.25x trackpadSensitivity tuned for phone-to-desktop cursor travel |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `UserPreferences` | `2.5` | `verified` | Upper clamp 2.5x for trackpadSensitivity matching UI slider maximum |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `UserPreferences.maxDisplayScaleFactor` | `1.25` | `verified` | Upper 1.25x virtual display UI scale cap for larger readable desktop text |
| `ios/JustRemoteiOS/Core/HostStore.swift` | `UserPreferences.minDisplayScaleFactor` | `0.50` | `verified` | Lower 0.50x virtual display UI scale cap for denser desktop workspace |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.doubleTapRadiusPt` | `28.0` | `verified` | 28 pt max distance between taps to recognize double/triple-tap or tap-drag |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.dragSlopPt` | `6.5` | `verified` | 6.5 pt single-finger movement deadzone before starting pointer move/drag/scroll |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.emitScroll` | `0.01` | `verified` | 0.01 pt sub-pixel scroll delta noise floor avoiding redundant zero scroll packets |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.emitScroll` | `0.35` | `verified` | EMA new-sample weight 0.35 smoothing two-finger/direct scroll velocity |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.emitScroll` | `0.65` | `verified` | EMA history weight 0.65 (1 - 0.35) smoothing scroll velocity against touch jitter |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.lastTapTime` | `10` | `verified` | Initial sentinel -10 s so first tap near t=0 never triggers false double-tap |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.minFrameDt` | `0.004` | `verified` | 4 ms minimum frame dt (250 Hz cap) preventing velocity spikes on coalesced touches |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.movePointer.scale` | `1.35` | `verified` | Max +1.35x dynamic pointer acceleration bonus (up to 2.35x total at fast flicks) |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.movePointer.scale` | `850.0` | `verified` | 850 pt/s reference finger speed for linear macOS-style pointer acceleration ramp |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.movePointer.w` | `150.0` | `verified` | 150 pt minimum effective surface height floor preventing extreme Y sensitivity |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.movePointer.w` | `200.0` | `verified` | 200 pt minimum effective surface width floor preventing extreme X sensitivity |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.multiTapSlopPt` | `14.0` | `verified` | 14 pt max per-finger drift for 2-finger right-click and 3-finger keyboard tap |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.pinchMinSpanPt` | `18.0` | `verified` | 18 pt minimum 2-finger span change before committing canvas pinch-to-zoom |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.scrollGain` | `1.65` | `verified` | 1.65x scroll delta gain mapping iOS point travel to macOS pixel scroll feel |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.scrollPause` | `0.10` | `verified` | 100 ms max pause before liftoff to engage inertial scroll momentum |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.sensitivity` | `1.25` | `verified` | Default 1.25x trackpad sensitivity matching UserPreferences default |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.surfaceSize` | `300` | `verified` | Fallback 300 pt surface height before UIKit layout reports actual bounds |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.surfaceSize` | `400` | `verified` | Fallback 400 pt surface width before UIKit layout reports actual bounds |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.swipeCommitPt` | `34.0` | `verified` | 34 pt minimum 3-finger centroid displacement to trigger Mission Control/Spaces |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.tapSlopPt` | `10.0` | `verified` | 10 pt max single-finger travel for tap recognition and scroll/drag base slop |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.tapWindowSec` | `0.30` | `verified` | 300 ms max tap duration and inter-tap window for double/triple-click |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.tickMomentum` | `12.0` | `verified` | 12 pt/s velocity cutoff terminating inertial scroll momentum cleanly |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.tickMomentum.decay` | `0.92` | `verified` | 0.92 per-60Hz-frame exponential decay matching smooth macOS/iOS scroll friction |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.tickMomentum.decay` | `60.0` | `verified` | 60 Hz reference frame rate normalizing momentum decay across 60/120 Hz displays |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesBegan` | `0.14` | `verified` | 140 ms window rejecting late palm/second touch once 1-finger move/scroll started |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesBegan` | `24.0` | `verified` | 24 pt travel threshold rejecting accidental second touch during active 1-finger move |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesBegan` | `3` | `verified` | 3-finger touch count state transition entering threeFingerPending |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesEnded` | `3` | `verified` | Triple-click max count cap (3) and 3-finger centroid snapshot check |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesEnded` | `4.0` | `verified` | 4 pt relaxation (swipeCommitPt - 4) for fast 3-finger flicks ending within tapWindow |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesEnded` | `45.0` | `verified` | 45 pt/s minimum liftoff scroll speed required to start inertial momentum |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.001` | `verified` | 1 ms per-touch timestamp delta floor avoiding zero-dt division |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.01` | `verified` | 0.01 pt sub-pixel movement filter in heldDrag and twoFingerPanning |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.085` | `verified` | 85 ms minimum dwell before committing slower 3-finger drag over swipe |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.12` | `verified` | 12% relative 2-finger span change minimum for pinch when already zoomed |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.16` | `verified` | Stricter 16% relative span change to initiate zoom-in from unzoomed rest state |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.22` | `verified` | 220 ms max duration for fast 3-finger flick to commit swipe over 3-finger drag |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.25` | `verified` | Cosine floor -0.25 ensuring 2-finger scroll fingers are not strongly opposing |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.55` | `verified` | Cosine ceiling 0.55 ensuring 2-finger pinch vectors are not parallel scrolling |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.60` | `verified` | Max span change < 0.60 * centroid travel to classify 2-finger motion as scroll |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `0.74` | `verified` | 4-finger radius contraction <= 0.74x triggers Launchpad pinch gesture |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `1.15` | `verified` | Pinch requires span delta >= 1.15x centroid translation to beat parallel scroll |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `1.28` | `verified` | 4-finger radius expansion >= 1.28x triggers Show Desktop spread gesture |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `1.45` | `verified` | 1.45x stricter pinch span floor (~26 pt) when zooming in from unzoomed rest |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `18.0` | `verified` | Max 18 pt radius change keeping 4-finger swipe distinct from pinch/spread |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `24.0` | `verified` | +/-24 pt absolute 4-finger radius delta triggering Show Desktop or Launchpad |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `3` | `verified` | 3-finger touch count guard for centroid snapshot and threeFingerPending |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `30.0` | `verified` | 30 pt minimum 4-finger start radius before enabling ratio-based pinch/spread |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `4` | `verified` | Minimum 4 active touches required for 4-finger Launchpad/Desktop/swipe gestures |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `420.0` | `verified` | 420 pt/s upper speed bound distinguishing deliberate 3-finger drag from fast flick |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `46.0` | `verified` | 46 pt minimum centroid travel to commit 4-finger Mission Control/Spaces swipe |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved` | `520.0` | `verified` | 520 pt/s minimum flick speed committing 3-finger swipe ahead of 3-finger drag |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved.dot` | `6.0` | `verified` | 6 pt per-finger travel floor before computing reliable direction dot product |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved.dt` | `120.0` | `verified` | 1/120 s (8.33 ms ProMotion frame) dt floor stabilizing pointer/scroll speed |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved.elapsed` | `0.008` | `verified` | 8 ms (~120 Hz) elapsed time floor preventing division spike in 3-finger speed |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved.radialOK` | `0.70` | `verified` | Single-anchor pinch requires span change >= 70% of moving finger travel |
| `ios/JustRemoteiOS/Core/MacGestureEngine.swift` | `MacGestureEngine.touchesMoved.radialOK` | `6.0` | `verified` | 6 pt minimum travel on both fingers confirming symmetric 2-finger pinch |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.codeToKeyTable` | `12` | `verified` | Standard ANSI keyboard function keys F1 through F12 |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.entry` | `122` | `verified` | ASCII code 122 ('z') upper bound of lowercase Latin letters a-z |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.entry` | `48` | `verified` | ASCII code 48 ('0') lower bound of decimal digits 0-9 |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.entry` | `57` | `verified` | ASCII code 57 ('9') upper bound of decimal digits 0-9 |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.entry` | `97` | `verified` | ASCII code 97 ('a') lower bound of lowercase Latin letters a-z |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.keyForCode` | `4` | `verified` | W3C UI Events 'KeyA'..'KeyZ' physical code string length (4 chars) |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.keyForCode` | `6` | `verified` | W3C UI Events 'Digit0'..'Digit9' physical code string length (6 chars) |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `122` | `verified` | ASCII code 122 ('z') upper bound of lowercase Latin letters a-z |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `48` | `verified` | ASCII code 48 ('0') lower bound of decimal digits 0-9 |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `57` | `verified` | ASCII code 57 ('9') upper bound of decimal digits 0-9 |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `65` | `verified` | ASCII code 65 ('A') lower bound of uppercase Latin letters A-Z |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `90` | `verified` | ASCII code 90 ('Z') upper bound of uppercase Latin letters A-Z |
| `ios/JustRemoteiOS/Core/NativeKeyboardRouter.swift` | `ANSIKeyMap.mapASCII` | `97` | `verified` | ASCII code 97 ('a') lower bound of lowercase Latin letters a-z |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `MicAudioPacketizer.appendPCMBytes.header` | `20` | `verified` | 20 ms packet duration step (960 samples / 48 kHz) advancing packet timestamps |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `MicAudioPacketizer.sampleRate` | `48000` | `verified` | 48 kHz mono PCM rate matching macOS virtual microphone AudioServerPlugIn |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `MicAudioPacketizer.samplesPerPacket` | `960` | `verified` | 960 samples per 20 ms frame at 48 kHz (1920 bytes Int16 LE per packet) |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.limiterKnee` | `0.70` | `verified` | 0.70 full-scale (~-3.1 dBFS) soft-limiter knee before tanh saturation |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.maxGain` | `16.0` | `verified` | 16x (+24 dB) adaptive speech AGC gain cap limiting background noise amplification |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.nextGain` | `0.08` | `verified` | Slow 0.08 decay factor returning AGC gain toward 1.0 during silence |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.nextGain` | `0.28` | `verified` | Moderate 0.28 release/boost smoothing factor ramping speech gain up smoothly |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.nextGain` | `0.65` | `verified` | Fast 0.65 attack factor pulling AGC gain down quickly on loud speech peaks |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.noiseFloorPeak` | `0.002` | `verified` | 0.002 (~-54 dBFS) noise gate peak floor avoiding gain boost on silence |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.peakAmplitude` | `32768.0` | `verified` | Int16 full-scale magnitude 2^15 (32768) normalizing signed 16-bit PCM to [-1,1] |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.softLimit.capped` | `0.98` | `verified` | 0.98 (~-0.18 dBFS) soft-limiter output ceiling preventing Int16 digital clipping |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicGainStage.targetSpeechPeak` | `0.45` | `verified` | 0.45 (~-7 dBFS) target speech peak leaving headroom below 0.70 limiter knee |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicStreamer.convertToPCMInt16` | `1.001` | `verified` | Unity-gain bypass tolerance (<= 1.001) skipping soft-limiter on resampled Int16 path |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicStreamer.convertToPCMInt16` | `32767.0` | `verified` | Int16.max (32767) scale factor quantizing normalized [-1,1] float audio to Int16 LE |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicStreamer.convertToPCMInt16.cap` | `64.0` | `verified` | 64-frame output capacity margin/floor for AVAudioConverter resampler tail |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicStreamer.convertToPCMInt16.s` | `1.001` | `verified` | Unity-gain bypass tolerance (> 1.001) enabling soft-limiter on Float32 fast path |
| `ios/JustRemoteiOS/Core/PhoneMicStreamer.swift` | `PhoneMicStreamer.convertToPCMInt16.s` | `32768.0` | `verified` | Int16 full-scale divisor 2^15 converting resampled Int16 to float before AGC gain |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameEncoding.aacADTS` | `6` | `verified` | JR v1 wire encoding ID 6 = AAC-LC ADTS audio per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameEncoding.h264AnnexB` | `4` | `verified` | JR v1 wire encoding ID 4 = H.264 Annex-B video per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameEncoding.hevcAnnexB` | `5` | `verified` | JR v1 wire encoding ID 5 = HEVC Annex-B video per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameEncoding.pcmS16LE` | `8` | `verified` | JR v1 wire encoding ID 8 = 48 kHz mono Int16 LE mic PCM per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameEncoding.qoiLzfse` | `7` | `verified` | JR v1 wire encoding ID 7 = LZFSE-compressed QOI lossless image per PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameHeader` | `0x01` | `verified` | JR v1 binary header flags bit 0 (0x01) indicating video keyframe/IDR |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameHeader` | `0x02` | `verified` | JR v1 binary header flags bit 1 (0x02) indicating forced crisp tile overlay |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header` | `24` | `verified` | JR v1 32-byte binary header byte offset 24 for UInt64 BE timestampMs |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header` | `3` | `verified` | JR v1 32-byte binary header byte offset 3 for UInt8 frameType |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header` | `4` | `verified` | JR v1 32-byte binary header byte offset 4 for UInt8 encoding |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header` | `5` | `verified` | JR v1 32-byte binary header byte offset 5 for UInt8 flags |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header` | `8` | `verified` | JR v1 32-byte binary header byte offset 8 for UInt32 BE frameId |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.displayW` | `12` | `verified` | JR v1 32-byte binary header byte offset 12 for UInt16 BE displayW |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.displayW` | `14` | `verified` | JR v1 32-byte binary header byte offset 14 for UInt16 BE displayH |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.tileW` | `20` | `verified` | JR v1 32-byte binary header byte offset 20 for UInt16 BE tileW |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.tileW` | `22` | `verified` | JR v1 32-byte binary header byte offset 22 for UInt16 BE tileH |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.tileX` | `16` | `verified` | JR v1 32-byte binary header byte offset 16 for UInt16 BE tileX |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.parse.header.tileX` | `18` | `verified` | JR v1 32-byte binary header byte offset 18 for UInt16 BE tileY |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameParser.readBE` | `8` | `verified` | 8 bits per byte left-shift accumulating big-endian fixed-width integers |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameType.audioFrame` | `5` | `verified` | JR v1 wire frameType 5 = Mac-to-iOS audioFrame per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameType.clipboardImage` | `6` | `verified` | JR v1 wire frameType 6 = clipboardImage per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameType.dirtyRectPatch` | `4` | `verified` | JR v1 wire frameType 4 = crisp dirtyRectPatch per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameType.h264Video` | `3` | `verified` | JR v1 wire frameType 3 = H.264/HEVC video frame per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `BinaryFrameType.micAudio` | `7` | `verified` | JR v1 wire frameType 7 = iOS-to-Mac micAudio per docs/PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.binaryHeaderSize` | `32` | `verified` | JR v1 fixed 32-byte big-endian binary frame header size per PROTOCOL.md |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.defaultPort` | `9876` | `verified` | Default JustRemote host HTTP/WebSocket listening TCP port 9876 |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.fileTransferChunkBytes` | `512` | `verified` | 512 KiB file transfer chunk size (512 * 1024) matching macOS host |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.magicByte0` | `0x4A` | `verified` | JR v1 binary frame magic byte 0 ASCII 'J' (0x4A) |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.magicByte1` | `0x52` | `verified` | JR v1 binary frame magic byte 1 ASCII 'R' (0x52) |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.maxClipboardImageBytes` | `6` | `verified` | 6 MiB max clipboard PNG image payload (6 * 1024 * 1024) matching macOS host |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.maxFileTransferBytes` | `50` | `verified` | 50 MiB max bidirectional file transfer size (50 * 1024 * 1024) matching host |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.minLegibleBitrateBps` | `0.80` | `verified` | 0.80 bps/pixel heuristic floor for legible desktop text in bitrate health check |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.minLegibleBitrateBps` | `2500000` | `verified` | 2.5 Mbps upper cap on minLegibleBitrateBps for high-resolution displays |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `JustRemoteProtocol.minLegibleBitrateBps` | `400000` | `verified` | 400 kbps lower floor on minLegibleBitrateBps for small displays/windows |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `ViewportRect.clamped` | `0.001` | `verified` | 0.001 minimum normalized viewport width/height preventing degenerate zero rect |
| `ios/JustRemoteiOS/Core/ProtocolModels.swift` | `ViewportRect.clamped.cx` | `0.999` | `verified` | 0.999 max normalized viewport origin leaving >= 0.001 span inside [0, 1] |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.handlePreAuthControlJSON.clientNonce` | `16` | `verified` | 16-byte (128-bit) random client nonce for QUIC mutual HMAC challenge-response |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.handlePreAuthControlJSON.code` | `4001` | `verified` | JustRemote auth error code 4001 mapped to 'unauthorized' (matches WS 4001) |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.handlePreAuthControlJSON.code` | `4029` | `verified` | JustRemote auth error code 4029 mapped to 'rate_limited' (matches WS 4029) |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.maxPendingAudioFrames` | `12` | `verified` | Max 12 queued 20 ms mic packets (240 ms) before drop-oldest keeps audio live |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.start` | `16` | `verified` | QUIC initialMaxStreamsBidirectional=16 giving headroom above 4 stream roles |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.start` | `16000000` | `verified` | 16 MB QUIC connection flow-control window (initialMaxData) for video bursts |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.start` | `30000` | `verified` | 30000 ms (30 s) QUIC idleTimeout safely exceeding 2.5 s client ping loop |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.start` | `4000000` | `verified` | 4 MB per-stream QUIC bidirectional flow-control window for IDR/crisp frames |
| `ios/JustRemoteiOS/Core/QUICTransportClient.swift` | `QUICTransportClient.start` | `65536` | `verified` | 64 KiB NWConnectionGroup receive handler max message size (required by API) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `CrispTileOverlay` | `0.99` | `verified` | Normalized width/height < 0.99 classifies crisp tile as partial zoomed overlay |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient` | `0.08` | `verified` | +/-8% aspect ratio tolerance matching adapted video despite even-pixel rounding |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient` | `4.0` | `verified` | 4.0 s probeSession request timeout safely above 3.5 s max cellular candidate probe |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient` | `4.5` | `verified` | 4.5 s probeSession resource timeout bounding total /api/ping probe lifecycle |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.applyClipboardFileOffer` | `8.5` | `verified` | 8.5 s auto-dismiss duration for incoming Mac clipboard file offer banner |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.armConnectHelloTimeout` | `10` | `verified` | 10 s timeout waiting for server hello after transport authentication |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.armIncomingFileTimeout.sec` | `0.05` | `verified` | 50 ms safety floor on configurable incomingFileIdleTimeoutSeconds (for tests) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.armLivenessWatchdog.probeWindowSec` | `1.2` | `verified` | 1.2 s lower bound on RTT-adaptive liveness watchdog probe window |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.armLivenessWatchdog.probeWindowSec` | `3.0` | `verified` | 3.0 s upper bound on RTT-adaptive liveness watchdog probe window |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.armLivenessWatchdog.probeWindowSec` | `4.0` | `verified` | 4.0x smoothed RTT multiplier sizing liveness watchdog pong wait window |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.beginIncomingFileTransfer` | `0.02` | `verified` | 2% initial progress floor showing immediate download start feedback |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.checkDisplayAdaptationComplete` | `60` | `verified` | 60 ms settle debounce after matching-aspect frame before hiding adaptation veil |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.clampVirtualDisplayLogicalSize.minDim` | `1920.0` | `verified` | 1920 pt max logical virtual display edge matching macOS host virtual display cap |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.clampVirtualDisplayLogicalSize.minDim` | `380.0` | `verified` | 380 pt min logical virtual display edge preventing unusable macOS window layout |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.cursorEchoSuppressionWindow` | `0.10` | `verified` | 100 ms base processing margin added to RTT-scaled cursor echo suppression |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.cursorEchoSuppressionWindow` | `0.16` | `verified` | 160 ms minimum cursor echo suppression window preventing snap-back on LAN |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.cursorEchoSuppressionWindow` | `1.5` | `verified` | 1.5x RTT multiplier sizing cursor echo suppression across WAN/Tailscale |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.cursorEchoSuppressionWindow` | `1.8` | `verified` | 1.8 s upper cap on cursor echo suppression so host cursor changes still appear |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.cursorEchoSuppressionWindow` | `40` | `verified` | 40 ms default RTT assumption when no RTT sample has been measured yet |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.defaultVideoDimensions` | `1200` | `verified` | Default 1200 px placeholder height (1920x1200 16:10) prior to first video frame |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.defaultVideoDimensions` | `1920` | `verified` | Default 1920 px placeholder width (1920x1200 16:10) prior to first video frame |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.displayAdaptationTimeoutSeconds` | `1.5` | `verified` | 1.5 s base margin for macOS virtual display reconfiguration + IDR keyframe |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.displayAdaptationTimeoutSeconds` | `30` | `verified` | 30 ms default RTT fallback when computing display adaptation timeout |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.displayAdaptationTimeoutSeconds` | `4.0` | `verified` | 4.0x RTT multiplier scaling display adaptation veil timeout for high-latency links |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.displayAdaptationTimeoutSeconds` | `5.0` | `verified` | 5.0 s upper cap ensuring display adaptation veil never hangs indefinitely |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.handleConnectionFailure.delay` | `1.6` | `verified` | 1.6x exponential reconnect backoff base (1s, 1.6s, 2.56s, 4.1s, 6s) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.handleConnectionFailure.delay` | `6.0` | `verified` | 6.0 s maximum reconnect retry interval keeping recovery responsive |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.handleIncomingFileChunk` | `0.05` | `verified` | 5% lower progress clamp once first incoming file chunk is written |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.handleIncomingFileChunk` | `0.99` | `verified` | 99% upper progress clamp until final SHA-256 verification succeeds |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.incomingFileIdleTimeoutSeconds` | `15.0` | `verified` | 15 s default idle stall timeout between incoming Mac file fetch chunks |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.layoutAspectShiftThreshold` | `0.06` | `verified` | 6% relative viewport aspect change threshold triggering layout adaptation veil |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.logDiagnostic.c` | `180` | `verified` | 180-character diagnostic message truncation limit keeping ring buffer compact |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.logDiagnostic.c` | `24` | `verified` | 24-character diagnostic category truncation limit for structured logs |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData` | `0.25` | `verified` | 25% minimum downscale floor before rejecting oversized clipboard PNG image |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData` | `0.72` | `verified` | 0.72x iterative dimension scale (~52% pixel area per step) fitting 6 MiB PNG cap |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData` | `8` | `verified` | ISO 15948 8-byte PNG signature length check for fast passthrough |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x0A` | `verified` | ISO 15948 PNG signature LF bytes (0x0A at indices 5 and 7) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x0D` | `verified` | ISO 15948 PNG signature CR byte (0x0D at index 4) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x1A` | `verified` | ISO 15948 PNG signature DOS EOF byte (0x1A at index 6) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x47` | `verified` | ISO 15948 PNG signature ASCII 'G' (0x47 at index 3) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x4E` | `verified` | ISO 15948 PNG signature ASCII 'N' (0x4E at index 2) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x50` | `verified` | ISO 15948 PNG signature ASCII 'P' (0x50 at index 1) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.pngMagic` | `0x89` | `verified` | ISO 15948 PNG signature high-bit leading byte (0x89 at index 0) |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.preparePNGData.scale` | `0.75` | `verified` | Initial 0.75x downscale factor when raw clipboard PNG exceeds 6 MiB limit |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.probeCandidate` | `200` | `verified` | HTTP 200 OK status required for /api/ping candidate endpoint selection |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.probeTimeoutSeconds` | `1.4` | `verified` | 1.4 s /api/ping timeout for local LAN/Bonjour candidates |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.probeTimeoutSeconds` | `3.0` | `verified` | 3.0 s /api/ping timeout for remote Tailscale candidates on Wi-Fi |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.probeTimeoutSeconds` | `3.5` | `verified` | 3.5 s /api/ping timeout for remote candidates over pure cellular networks |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.quicCloseFailure` | `1008` | `verified` | RFC 6455 WS Policy Violation close code 1008 mirrored in QUIC close mapping |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.quicConnectTimeoutMilliseconds` | `1500` | `verified` | 1500 ms QUIC handshake timeout on LAN/Bonjour before falling back to WebSocket |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.quicConnectTimeoutMilliseconds` | `3000` | `verified` | 3000 ms QUIC handshake timeout on remote/Tailscale before falling back to WS |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.recoveryKeyframeCooldownSeconds` | `0.35` | `verified` | 350 ms lower floor on keyframe request cooldown preventing IDR storms on LAN |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.recoveryKeyframeCooldownSeconds` | `1.5` | `verified` | 1.5x RTT multiplier spacing recovery keyframe requests until IDR can arrive |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.recoveryKeyframeCooldownSeconds` | `2.5` | `verified` | 2.5 s upper cap on recovery keyframe cooldown over high-latency links |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.sanitizeIncomingFileName` | `180` | `verified` | 180-char filename cap staying safely under APFS 255-byte component limit |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.scheduleAutoUnlockIfNeeded` | `350` | `verified` | 350 ms delay after lock/foreground transition before Face ID auto-unlock prompt |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.scheduleOneShotQUICUpgrade` | `1.5` | `verified` | 1.5 s /api/ping probe timeout for background one-shot WS-to-QUIC upgrade |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.sendFileToMac` | `0.02` | `verified` | 2% initial upload progress feedback on fileDropStart |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.sendFileToMac` | `0.95` | `verified` | 95% upload progress cap until Mac replies with fileDropResult save confirmation |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.sendFileToMac` | `20` | `verified` | 20 s timeout waiting for Mac fileDropResult after sending final file chunk |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.setVirtualDisplay.showVeil` | `0.01` | `verified` | 0.01 safe denominator floor guarding relative aspect-ratio shift division |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.setVirtualDisplay.showVeil` | `40` | `verified` | >40 pt logical virtual display dimension delta triggers adaptation veil |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.shouldAcceptCrispTile.maxLag` | `16.7` | `verified` | 16.7 ms (~60 Hz) frame period converting RTT to tolerable crisp tile frame lag |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.shouldAcceptCrispTile.maxLag` | `30` | `verified` | 30 ms default RTT fallback when computing crisp tile frame-lag tolerance |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.shouldAcceptCrispTile.maxLag` | `4` | `verified` | Max 4-frame lag tolerance accepting initial crisp tile behind newer video frames |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.showGestureBadge` | `900` | `verified` | 900 ms transient HUD display duration for multi-finger gesture badge |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.showToast` | `2.6` | `verified` | 2.6 s auto-dismiss duration for transient status toast banners |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.smoothedRTT.alpha` | `0.25` | `verified` | 0.25 EWMA weight dampening upward RTT spikes in smoothed RTT estimate |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.smoothedRTT.alpha` | `0.35` | `verified` | 0.35 EWMA weight tracking RTT improvements faster than upward spikes |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.socketCloseFailure` | `4001` | `verified` | JustRemote private close code 4001 (RFC 6455 4000-4999) for invalid token |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.socketCloseFailure` | `4008` | `verified` | JustRemote private close code 4008 (RFC 6455 4000-4999) for auth/connect timeout |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.socketCloseFailure` | `4029` | `verified` | JustRemote private close code 4029 (RFC 6455 4000-4999) for auth rate limit |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.startConnectionAttempt` | `2.5` | `verified` | 2.5 s wake delay after sending Wake-on-LAN packet before re-probing Mac |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.startPingLoop` | `2.5` | `verified` | 2.5 s periodic keepalive ping interval driving RTT stats and QUIC liveness |
| `ios/JustRemoteiOS/Core/RemoteClient.swift` | `RemoteClient.transientFailureDismissSeconds` | `8` | `verified` | 8 s auto-dismiss duration for transient home-screen connection failure banners |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `AudioTapBridge.handle` | `0.004` | `verified` | 0.004 RMS (~-48 dBFS) noise floor subtracted before voice level normalization |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `AudioTapBridge.handle` | `0.14` | `verified` | 0.14 RMS (~-17 dBFS) speech span normalizing audio level meter into [0, 1] |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `AudioTapBridge.handle.shouldEmit` | `0.065` | `verified` | 65 ms (~15 Hz) audio meter UI throttle avoiding excessive main-actor updates |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceDictationEngine.attachRecognitionTask` | `1110` | `verified` | Apple Speech kAFAssistantErrorDomain code 1110 ('No speech detected') benign pause |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceDictationEngine.finishAndCommit` | `260` | `verified` | 260 ms grace window waiting for SFSpeechRecognizer final result after endAudio() |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceDictationEngine.rotateRecognitionRequestIfPossible` | `24` | `verified` | Max 24 speech recognition task rotations per session guarding infinite error loops |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.ingest.tsRolled` | `0.8` | `verified` | 0.8 s forward jump in first segment timestamp signals new utterance vs revision |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision` | `0.45` | `verified` | 45% base LCS character overlap classifying continuous partials as same utterance |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision` | `0.55` | `verified` | 55% stricter LCS overlap required after >= 1.0 s pause to treat as revision |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision` | `0.75` | `verified` | 75% high LCS overlap required after terminal punctuation + 0.8 s pause |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision` | `0.8` | `verified` | 0.8 s pause threshold separating post-punctuation new sentence from live revision |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision` | `3` | `verified` | <=3-char short utterance heuristic allowing higher early-partial churn |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision.charsA` | `64` | `verified` | 64-char prefix cap bounding LCS DP complexity to <= 4096 ops per partial |
| `ios/JustRemoteiOS/Core/VoiceDictationEngine.swift` | `VoiceTranscriptAccumulator.isLikelyRevision.charsB` | `64` | `verified` | 64-char prefix cap on newer transcript matching charsA LCS complexity bound |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.buildMagicPacket` | `0xFF` | `verified` | Wake-on-LAN magic packet 6-byte 0xFF synchronization header byte |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.buildMagicPacket` | `16` | `verified` | Wake-on-LAN spec 16 consecutive repetitions of the 6-byte target MAC address |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.buildMagicPacket` | `6` | `verified` | IEEE 802 6-byte MAC length check and 6-byte 0xFF WoL sync stream count |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.buildMagicPacket.bytes` | `16` | `verified` | Hexadecimal radix 16 parsing colon-separated MAC octets into UInt8 bytes |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.buildMagicPacket.packet` | `102` | `verified` | Standard 102-byte Wake-on-LAN magic packet capacity (6 + 16 * 6 bytes) |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.normalizeMACAddress` | `16` | `verified` | Hexadecimal radix 16 validating each 2-digit MAC octet |
| `ios/JustRemoteiOS/Core/WakeOnLAN.swift` | `WakeOnLAN.normalizeMACAddress` | `6` | `verified` | IEEE 802 6-octet (48-bit) MAC address format length |
| `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` | `WebSocketTransportClient.makeParameters` | `10` | `verified` | TCP keepaliveIdle = 10 s idle period before sending keepalive probes |
| `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` | `WebSocketTransportClient.makeParameters` | `16` | `verified` | 16 MiB NWProtocolWebSocket maximumMessageSize (16 * 1024 * 1024) for crisp tiles |
| `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` | `WebSocketTransportClient.makeParameters` | `3` | `verified` | TCP keepaliveCount = 3 missed probes before declaring dead socket (~25 s total) |
| `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` | `WebSocketTransportClient.makeParameters` | `5` | `verified` | TCP keepaliveInterval = 5 s spacing between keepalive probes |
| `ios/JustRemoteiOS/Core/WebSocketTransportClient.swift` | `WebSocketTransportClient.makeParameters` | `8` | `verified` | TCP connectionTimeout = 8 s bounding stalled WebSocket TCP SYN handshake |
| `ios/JustRemoteiOS/UI/FloatingQuickDock.swift` | `UnifiedFloatingPill.connectionHealth` | `180` | `verified` | 180 ms RTT threshold separating .fair (<=180 ms) from .poor (>180 ms) indicator |
| `ios/JustRemoteiOS/UI/FloatingQuickDock.swift` | `UnifiedFloatingPill.connectionHealth` | `60` | `verified` | 60 ms RTT threshold separating .good (<=60 ms) from .fair connection indicator |
| `ios/JustRemoteiOS/UI/FloatingQuickDock.swift` | `UnifiedFloatingPill.isLowQualityLink` | `10` | `verified` | 10 fps motion floor avoiding false low-bitrate alert on static idle desktop |
| `ios/JustRemoteiOS/UI/HoverMacBookDeck.swift` | `HoverModifierKeyPolicy.holdThreshold` | `0.22` | `verified` | 220 ms press threshold separating sticky modifier tap (<0.22 s) from physical hold |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.preferredMinificationFilter` | `0.55` | `verified` | 0.55 pixel-scale threshold switching from .linear (sharp text) to .trilinear mipmap |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize` | `1180` | `verified` | Fallback 1180 pt logical virtual display width when viewport geometry unmeasured |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize` | `50` | `verified` | 50 pt minimum valid viewport dimension guard against collapsed SwiftUI layout |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize` | `830` | `verified` | Fallback 830 pt logical virtual display height when viewport geometry unmeasured |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.interp` | `1180.0` | `verified` | 1180 pt iPhone baseline logical long edge for comfortable macOS Retina readability |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.interp` | `260.0` | `verified` | 260 pt interpolation span scaling baseline long edge from 1180 (phone) to 1440 (iPad) |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.t` | `370.0` | `verified` | 370 pt short-side span interpolating 390 pt (iPhone) to 760 pt (iPad) into [0, 1] |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.t` | `390.0` | `verified` | 390 pt reference iPhone logical short side (iPhone 14/15/16 baseline width) |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.targetLong` | `1180.0` | `verified` | 1180 pt minimum baseline virtual display long edge before applying user scaleFactor |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.recommendedVirtualDisplayLogicalSize.targetLong` | `1480.0` | `verified` | 1480 pt baseline long-edge cap keeping 2x Retina desktop crisp within <=2960 px |
| `ios/JustRemoteiOS/UI/RemoteCanvasContainer.swift` | `RemoteCanvasZoomController.screenScale` | `3.0` | `verified` | Default 3.0x Retina screen scale fallback (OLED iPhone) before window scale updates |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `MacInputFocusPolicy.Context.now` | `100` | `verified` | Non-zero 100 s default timestamp in policy Context allowing cooldown math in tests |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `MacInputFocusPolicy.manualDismissCooldownSeconds` | `1.2` | `verified` | 1.2 s cooldown after manual keyboard dismiss before Mac click focus re-opens it |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `SessionView.scheduleAdaptiveVirtualDisplaySync` | `0.01` | `verified` | 0.01 safe denominator floor guarding relative viewport aspect-shift division |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `SessionView.scheduleAdaptiveVirtualDisplaySync` | `10` | `verified` | 10 pt keyboardHeight guard skipping virtual display resize while keyboard is visible |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `SessionView.scheduleAdaptiveVirtualDisplaySync` | `220` | `verified` | 220 ms debounce coalescing rotation/fold/split-view resize bursts before host sync |
| `ios/JustRemoteiOS/UI/SessionView.swift` | `SessionView.scheduleAdaptiveVirtualDisplaySync` | `50` | `verified` | 50 pt minimum viewport dimension guard ignoring collapsed layout during transitions |
| `macos/Sources/JustRemoteCore/AppSwitcher.swift` | `AppSwitcher.displayName` | `4` | `verified` | Length of ".app" suffix stripped from macOS bundle display name |
| `macos/Sources/JustRemoteCore/AppSwitcher.swift` | `AppSwitcher.png` | `4` | `verified` | 4 samplesPerPixel (RGBA) for 8-bit PNG app icon bitmap |
| `macos/Sources/JustRemoteCore/AppSwitcher.swift` | `AppSwitcher.png` | `8` | `verified` | 8 bitsPerSample (32-bit RGBA) for NSBitmapImageRep icon rendering |
| `macos/Sources/JustRemoteCore/AppSwitcher.swift` | `AppSwitcher.png` | `80` | `verified` | 80x80 px app icon thumbnail (2x Retina for 40pt Edge Capsule icon) |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.encode` | `32` | `verified` | CoreAudio Float32 PCM input validation (mBitsPerChannel == 32) |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.encodeSingleAACFrameLocked` | `7` | `verified` | ISO 14496-3 7-byte ADTS header size without CRC (protection_absent=1) |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0x01` | `verified` | ISO 14496-3 ADTS 1-bit mask for channel_configuration MSB in byte 2 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0x03` | `verified` | ISO 14496-3 ADTS 2-bit mask for channel_configuration & frame_length MSB |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0x07` | `verified` | ISO 14496-3 ADTS 3-bit mask for aac_frame_length low bits in byte 5 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0x0F` | `verified` | ISO 14496-3 ADTS 4-bit mask for sampling_frequency_index in byte 2 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0x1F` | `verified` | ISO 14496-3 ADTS buffer_fullness upper 5 bits of 0x7FF (VBR) in byte 5 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0xF1` | `verified` | ISO 14496-3 ADTS byte 1: syncword 0xF, MPEG-4 ID=0, layer=00, no CRC=1 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0xFC` | `verified` | ISO 14496-3 ADTS byte 6: buffer_fullness low 6 bits (0x3F<<2) + 0 blocks |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `0xFF` | `verified` | ISO 14496-3 ADTS byte 0 syncword 0xFF and byte 4 frame_length octet mask |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `11` | `verified` | ISO 14496-3 ADTS shift (>>11) extracting top 2 bits of 13-bit frame length |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `3` | `verified` | ISO 14496-3 ADTS sampleRateIndex=3 (48 kHz) & >>3 middle length shift |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `5` | `verified` | ISO 14496-3 ADTS shift (<<5) placing low 3 frame_length bits in byte 5 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader` | `6` | `verified` | ISO 14496-3 ADTS shift (<<6) placing profile & channel_configuration bits |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.makeADTSHeader.fullLen` | `7` | `verified` | ISO 14496-3 7-byte ADTS header added to raw AAC length for frame_length |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.outputBuffer` | `4096` | `verified` | 4096-byte scratch buffer exceeding max 1024-sample stereo AAC-LC packet |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.sampleRate` | `48000` | `verified` | Standard 48 kHz CoreAudio/ScreenCaptureKit system audio AAC sample rate |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.setupConverterLocked.bitRate` | `128000` | `verified` | 128 kbps stereo AAC-LC target bitrate for remote desktop system audio |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.setupConverterLocked.inDesc` | `32` | `verified` | CoreAudio Float32 PCM ASBD mBitsPerChannel = 32 |
| `macos/Sources/JustRemoteCore/AudioEncoder.swift` | `AudioEncoder.setupConverterLocked.inDesc` | `8` | `verified` | CoreAudio stereo Float32 frame size: 2 ch * 4 bytes = 8 bytes/frame |
| `macos/Sources/JustRemoteCore/AuthStore.swift` | `AuthRateLimiter.recordFailure` | `256` | `verified` | Rate-limiter table threshold triggering expired-IP prune against IP sweeps |
| `macos/Sources/JustRemoteCore/AuthStore.swift` | `AuthStore.saveToken` | `0o600` | `verified` | POSIX rw------- owner-only mode protecting pairing token in auth.json |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.buildCatalog.windows` | `140` | `verified` | Min window height (140pt) excluding tiny utility/chrome windows from picker |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.buildCatalog.windows` | `200` | `verified` | Min window width (200pt) excluding tiny utility/chrome windows from picker |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.makeStreamConfiguration` | `6` | `verified` | SCStreamConfiguration queueDepth=6 leaving headroom for latestFrame + crispQueue + 4 in-flight frames |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.makeStreamConfiguration` | `48000` | `verified` | 48kHz stereo PCM audio capture rate matching AAC-LC AudioEncoder input |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.makeStreamConfiguration` | `62` | `verified` | 1/62s (~16.13ms) SCStream floor preventing 60Hz VSync phase-beat drops while capping 120Hz displays at 60fps |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `ScreenCaptureKitProvider.noteUserInput.until` | `0.6` | `verified` | 600ms post-input dedupe bypass so subtle UI/cursor reactions are not skipped |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `stream.liveResize` | `0.05` | `verified` | 0.05 scaleFactor hysteresis avoiding spurious SCStream reconfig from float noise |
| `macos/Sources/JustRemoteCore/CaptureManager.swift` | `stream.skip.checkBounds` | `0.15` | `verified` | 150ms (~6.7Hz) throttle on CGWindow live-bounds polling during window capture |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticLog.defaultMaxEntries` | `200` | `verified` | Rolling detail ring cap (200 entries) keeping diagnostic snapshots concise |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticLog.defaultMaxMilestones` | `256` | `verified` | Pinned lifecycle milestone cap (256 entries) bounding long-session logs |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticLog.preservedHeadMilestones` | `32` | `verified` | Preserves first 32 startup/handshake milestones when milestone tail rolls |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticRecordStore.defaultMaxRecords` | `20` | `verified` | Retains latest 20 per-session diagnostic .txt files on disk via pruning |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticRecordStore.extractSubtitle` | `120` | `verified` | Max 120-char UI subtitle preview extracted from diagnostic report header |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticRecordStore.extractSubtitle.text` | `512` | `verified` | Reads first 512 bytes of report file to scan header lines cheaply |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticRecordStore.parseDate` | `17` | `verified` | Exact length (17 chars) of yyyy-MM-dd_HHmmss UTC session ID prefix |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `DiagnosticRecordStore.parseDate.prefix` | `17` | `verified` | Extracts 17-char yyyy-MM-dd_HHmmss timestamp prefix from session ID |
| `macos/Sources/JustRemoteCore/DiagnosticLog.swift` | `record.head` | `4` | `verified` | Caps preserved head milestones to maxMilestones/4 (25%) for small caps |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EEInnerOpcode.binaryJR` | `0x02` | `verified` | Protocol v1.3 E2EE inner opcode 0x02 for encrypted JR binary frames |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EEInnerOpcode.textJSON` | `0x01` | `verified` | Protocol v1.3 E2EE inner opcode 0x01 for encrypted JSON control text |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.ServerHandshake.complete` | `32` | `verified` | Validates 32-byte client nonce & 32-byte X25519 public key (RFC 7748) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.ServerHandshake.nonce` | `32` | `verified` | 32-byte (256-bit) CSPRNG server handshake nonce for HKDF salt/transcript |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.beginClientHandshake` | `32` | `verified` | Validates 32-byte server nonce & 32-byte X25519 public key (RFC 7748) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.beginClientHandshake.clientNonce` | `32` | `verified` | 32-byte (256-bit) CSPRNG client handshake nonce for HKDF salt/transcript |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.c2sNoncePrefix` | `0x00` | `verified` | ASCII NUL byte 3 of 4-byte "C2S\0" client-to-server AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.c2sNoncePrefix` | `0x32` | `verified` | ASCII "2" byte 1 of 4-byte "C2S\0" client-to-server AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.c2sNoncePrefix` | `0x43` | `verified` | ASCII "C" byte 0 of 4-byte "C2S\0" client-to-server AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.c2sNoncePrefix` | `0x53` | `verified` | ASCII "S" byte 2 of 4-byte "C2S\0" client-to-server AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.deriveKeys` | `128` | `verified` | Exact handshake transcript length: 2*32B nonces + 2*32B X25519 keys = 128B |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.deriveKeys` | `64` | `verified` | Exact HKDF-SHA256 salt length: 32B serverNonce + 32B clientNonce = 64B |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.deriveKeys.c2sKey` | `32` | `verified` | HKDF-SHA256 outputByteCount=32 bytes (256-bit AES-256-GCM C2S key) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.deriveKeys.s2cKey` | `32` | `verified` | HKDF-SHA256 outputByteCount=32 bytes (256-bit AES-256-GCM S2C key) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.makeNonce` | `12` | `verified` | Standard 12-byte (96-bit) AES-GCM IV (NIST SP 800-38D): 4B prefix + 8B seq |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.minimumEnvelopeBytes` | `16` | `verified` | AES-256-GCM 128-bit (16-byte) authentication tag length (NIST SP 800-38D) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.minimumEnvelopeBytes` | `8` | `verified` | 8-byte big-endian monotonic anti-replay sequence number in E2EE envelope |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.open.aad` | `9` | `verified` | 9-byte AES-GCM AAD header length (1B inner opcode + 8B big-endian seq) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.open.ciphertext` | `9` | `verified` | Ciphertext start offset immediately after 9-byte AAD header (1B + 8B) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.open.tagStart` | `16` | `verified` | Trailing 16-byte AES-256-GCM tag offset from end of envelope |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.readUInt64BE` | `8` | `verified` | 8-byte loop & 8-bit shift decoding big-endian UInt64 sequence number |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.s2cNoncePrefix` | `0x00` | `verified` | ASCII NUL byte 3 of 4-byte "S2C\0" server-to-client AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.s2cNoncePrefix` | `0x32` | `verified` | ASCII "2" byte 1 of 4-byte "S2C\0" server-to-client AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.s2cNoncePrefix` | `0x43` | `verified` | ASCII "C" byte 2 of 4-byte "S2C\0" server-to-client AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.s2cNoncePrefix` | `0x53` | `verified` | ASCII "S" byte 0 of 4-byte "S2C\0" server-to-client AES-GCM nonce prefix |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.seal` | `16` | `verified` | Reserves 16 bytes for AES-256-GCM authentication tag in sealed envelope |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.seal` | `9` | `verified` | Reserves 9 bytes for AAD header (1B opcode + 8B big-endian seq) |
| `macos/Sources/JustRemoteCore/E2EESession.swift` | `E2EESession.verifyServerProof` | `32` | `verified` | HMAC-SHA256 digest length = 32 bytes (256 bits) for mutual serverProof |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.maxConcurrentPerSession` | `4` | `verified` | Caps concurrent in-flight file drops per session at 4 to bound FD/disk use |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.sanitizeFileName` | `16` | `verified` | Max 16-char file extension preserved when truncating filenames >180 chars |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.sanitizeFileName` | `160` | `verified` | Truncates stem to 160 chars so stem + dot + 16-char ext fits 180-char cap |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.sanitizeFileName` | `180` | `verified` | Caps sanitized filename at 180 chars, well under POSIX 255-byte NAME_MAX |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.sanitizeFileName.cleaned` | `0x20` | `verified` | Strips ASCII C0 control characters (<0x20 space) from untrusted filenames |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.sanitizeFileName.cleaned` | `0x7F` | `verified` | Strips ASCII DEL control character (0x7F) from untrusted filenames |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.start` | `0o600` | `verified` | POSIX rw------- owner-only mode for staging temp file drops |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.start` | `128` | `verified` | Max 128-char transfer ID length bounding memory & preventing key abuse |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.uniqueDestinationURL` | `999` | `verified` | Tries macOS-style name (1)..(999) dedup before UUID suffix fallback |
| `macos/Sources/JustRemoteCore/FileDropReceiver.swift` | `FileDropReceiver.uniqueDestinationURL.suffix` | `6` | `verified` | 6-char UUID hex prefix fallback suffix after 999 filename collisions |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameEncoding.aacADTS` | `6` | `verified` | JR protocol wire encoding ID 6 for AAC ADTS audio frames (docs/PROTOCOL.md) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameEncoding.h264` | `4` | `verified` | JR protocol wire encoding ID 4 for H.264 Annex-B video (docs/PROTOCOL.md) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameEncoding.hevc` | `5` | `verified` | JR protocol wire encoding ID 5 for HEVC Annex-B video (docs/PROTOCOL.md) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameEncoding.pcmS16LE` | `8` | `verified` | JR protocol wire encoding ID 8 for uplink 16-bit LE PCM mic audio |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameEncoding.qoiLzfse` | `7` | `verified` | JR protocol wire encoding ID 7 for QOI+LZFSE lossless crisp frames |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameFlags.forcedCrisp` | `0x02` | `verified` | JR header flags bit 1 (0x02): crisp tile explicitly forced/requested |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameFlags.h264HardwareEncoded` | `0x02` | `verified` | JR header flags bit 1 (0x02): VideoToolbox hardware-encoded video frame |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameFlags.h264Keyframe` | `0x01` | `verified` | JR header flags bit 0 (0x01): video IDR keyframe flag (docs/PROTOCOL.md) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameFlags.retinaNativeCrop` | `0x01` | `verified` | JR header flags bit 0 (0x01): unscaled native Retina crisp crop |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameType.audioFrame` | `5` | `verified` | JR protocol frameType ID 5 for host-to-client system audio frame |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameType.clipboardImage` | `6` | `verified` | JR protocol frameType ID 6 for binary clipboard image frame |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameType.dirtyRectPatch` | `4` | `verified` | JR protocol frameType ID 4 for lossless micro-dirty rect patch |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameType.hardwareH264` | `3` | `verified` | JR protocol frameType ID 3 for hardware H.264/HEVC video frame |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `BinaryFrameType.micAudio` | `7` | `verified` | JR protocol frameType ID 7 for client-to-host uplink mic audio frame |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.readBE` | `8` | `verified` | 8 bits/byte shift assembling big-endian FixedWidthInteger header fields |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `12` | `verified` | Byte offset 12 in 32-byte JR header: displayW (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `14` | `verified` | Byte offset 14 in 32-byte JR header: displayH (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `16` | `verified` | Byte offset 16 in 32-byte JR header: tileX (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `18` | `verified` | Byte offset 18 in 32-byte JR header: tileY (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `20` | `verified` | Byte offset 20 in 32-byte JR header: tileW (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `22` | `verified` | Byte offset 22 in 32-byte JR header: tileH (UInt16 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `24` | `verified` | Byte offset 24 in 32-byte JR header: timestampMs (UInt64 BE) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `3` | `verified` | Byte offset 3 in 32-byte JR header: frameType (UInt8) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `4` | `verified` | Byte offset 4 in 32-byte JR header: encoding (UInt8) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `5` | `verified` | Byte offset 5 in 32-byte JR header: flags (UInt8) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameCodec.unpack.header` | `8` | `verified` | Byte offset 8 in 32-byte JR header: frameId (UInt32 BE, after 2B reserved) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.fnvOffset` | `14695981039346656037` | `verified` | Standard 64-bit FNV-1a offset basis 0xcbf29ce484222325 (Fowler-Noll-Vo spec) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.fnvPrime` | `1099511628211` | `verified` | Standard 64-bit FNV-1a prime 0x100000001b3 (Fowler-Noll-Vo spec) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.hash` | `4` | `verified` | 4 bytes/pixel for kCVPixelFormatType_32BGRA stride guard and grid sampling |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.hash.bpp` | `8` | `verified` | 8 bits/byte converting CGImage bitsPerPixel to bytesPerPixel |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGrid` | `24` | `verified` | 24x24 (576-point) uniform grid for low-CPU idle duplicate frame hashing |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGridHash.word` | `16` | `verified` | Bit shift (<<16) packing byte 2 (R) of 32-bit LE BGRA pixel word |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGridHash.word` | `24` | `verified` | Bit shift (<<24) packing byte 3 (A) of 32-bit LE BGRA pixel word |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGridHash.word` | `3` | `verified` | Byte index +3 (alpha byte) when reading 4-byte BGRA pixel word |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGridHash.word` | `4` | `verified` | Threshold bytesPerPixel>=4 to read full 32-bit pixel word vs 1-byte fallback |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `FrameContentHasher.sampleGridHash.word` | `8` | `verified` | Bit shift (<<8) packing byte 1 (G) of 32-bit LE BGRA pixel word |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.cropBGRA32PixelBuffer` | `32` | `verified` | 32 bits/pixel (4x8-bit BGRA) for CoreGraphics CGImage creation |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.cropBGRA32PixelBuffer` | `4` | `verified` | 4 bytes/pixel horizontal x0*4 byte offset for BGRA32 row memcpy |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.cropBGRA32PixelBuffer` | `8` | `verified` | 8 bits/component for sRGB BGRA32 CGImage creation |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.cropBGRA32PixelBuffer.srcBPR` | `4` | `verified` | Packed BGRA32 destination row stride (width * 4 bytes/pixel) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.encodeJPEG` | `0.1` | `verified` | Lower clamp (0.1) on ImageIO JPEG lossy compression quality [0.1, 1.0] |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.encodeViewportCrisp` | `3` | `verified` | Numerator of 3/4 ratio: keep lossless unless JPEG saves >25% bytes |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.encodeViewportCrisp` | `4` | `verified` | Denominator of 3/4 ratio: keep lossless unless JPEG saves >25% bytes |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.encodeViewportCrisp.floorEdge` | `1440` | `verified` | 1440px min floor when downscaling over-budget JPEG (matches compact tier) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.encodeViewportCrisp.scale` | `0.85` | `verified` | Max 0.85x downscale factor so over-budget JPEG resize meaningfully reduces size |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `ImageIOFrameEncoder.resize` | `8` | `verified` | 8 bits/component for sRGB BGRA32 CGBitmapContext high-quality resize |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x40` | `verified` | QOI_OP_DIFF 2-bit tag 01xxxxxx (0x40) per QOI v1.0 specification |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x66` | `verified` | QOI header magic byte 3 ASCII "f" (0x66) of "qoif" signature |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x69` | `verified` | QOI header magic byte 2 ASCII "i" (0x69) of "qoif" signature |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x6F` | `verified` | QOI header magic byte 1 ASCII "o" (0x6F) of "qoif" signature |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x71` | `verified` | QOI header magic byte 0 ASCII "q" (0x71) of "qoif" signature |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0x80` | `verified` | QOI_OP_LUMA 2-bit tag 10xxxxxx (0x80) per QOI v1.0 specification |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0xC0` | `verified` | QOI_OP_RUN 2-bit tag 11xxxxxx (0xC0) per QOI v1.0 specification |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0xFD` | `verified` | QOI_OP_RUN max-length 62 byte (0xC0 + 61 = 0xFD) per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0xFE` | `verified` | QOI_OP_RGB 8-bit tag (0xFE) followed by 3 RGB bytes per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `0xFF` | `verified` | Byte mask 0xFF writing big-endian width/height bytes in 14-byte QOI header |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `10` | `verified` | QOI header byte offset 10: height bits 15..8 (big-endian) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `11` | `verified` | QOI header byte offset 11: height bits 7..0 (big-endian) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `12` | `verified` | QOI header byte offset 12: channels field (4 = RGBA) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `13` | `verified` | QOI header byte offset 13: colorspace field (0 = sRGB with linear alpha) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `16` | `verified` | Bit shift (>>16) extracting byte 1 of big-endian width/height in QOI header |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `24` | `verified` | Bit shift (>>24) extracting MSB of big-endian width/height in QOI header |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `3` | `verified` | QOI header byte 3 ("f") and QOI_OP_RGB +3 blue byte offset |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `31` | `verified` | QOI_OP_LUMA max green diff (+31 in -32...31) per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `32` | `verified` | QOI_OP_LUMA green diff bias (+32 for -32...31) per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `4` | `verified` | QOI 4-channel RGBA header, 4B/px cap, 4-bit shift, 4B QOI_OP_RGB, 4B len hdr |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `5` | `verified` | QOI header byte offset 5: width bits 23..16 (big-endian) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `6` | `verified` | QOI header byte offset 6: width bits 15..8 (big-endian) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `62` | `verified` | QOI_OP_RUN max run length 62 (63/64 reserved for 0xFE/0xFF tags) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `64` | `verified` | Zero-initializes 64-entry QOI running pixel index table per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `7` | `verified` | QOI header byte 7, QOI_OP_LUMA dr/db max (+7), and 7 zero end-marker bytes |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `8` | `verified` | QOI header byte 8, >>8 shift, QOI_OP_LUMA +8 bias, and 8-byte end marker |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE` | `9` | `verified` | QOI header byte offset 9: height bits 23..16 (big-endian) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.b` | `16` | `verified` | Bit shift (>>16) extracting red byte from little-endian BGRA32 UInt32 |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.b` | `8` | `verified` | Bit shift (>>8) extracting green byte from little-endian BGRA32 UInt32 |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.dstCap` | `4096` | `verified` | Min 4KiB LZFSE destination buffer headroom for small incompressible tiles |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.dstCap` | `8` | `verified` | 12.5% (qoiLen/8) LZFSE destination headroom above raw QOI size |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.hash` | `2805` | `verified` | Precomputed 255*11=2805 opaque alpha term in QOI hash (r*3+g*5+b*7+a*11)%64 |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.hash` | `3` | `verified` | QOI v1.0 index hash multiplier for red channel (r * 3) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.hash` | `5` | `verified` | QOI v1.0 index hash multiplier for green channel (g * 5) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.hash` | `63` | `verified` | Bitmask (& 63) implementing mod-64 indexing into 64-entry QOI pixel table |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.hash` | `7` | `verified` | QOI v1.0 index hash multiplier for blue channel (b * 7) |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.out` | `14` | `verified` | 14-byte QOI file header size in worst-case output buffer allocation |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.out` | `5` | `verified` | QOI spec worst-case 5 bytes/pixel (QOI_OP_RGBA) buffer allocation bound |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.out` | `8` | `verified` | 8-byte QOI stream end marker (7x0x00 + 0x01) in output buffer allocation |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.outIdx` | `14` | `verified` | Initial QOI pixel write offset immediately after 14-byte QOI header |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.payload` | `4` | `verified` | 4-byte big-endian uncompressed QOI length prefix before LZFSE stream |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.prevBGRA` | `0xFF000000` | `verified` | QOI spec initial previous pixel (r=0,g=0,b=0,a=255) in LE BGRA32 layout |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.px` | `0xFF000000` | `verified` | Forces opaque alpha=255 on BGRA32 pixel to match precomputed 255*11 hash |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.rowPixels` | `4` | `verified` | 4 bytes/pixel horizontal crop offset (cropX * 4) in BGRA32 scanline |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.table` | `64` | `verified` | Allocates 64-entry QOI running pixel lookup table per QOI v1.0 spec |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `0xFF` | `verified` | Byte mask 0xFF serializing 4-byte BE uncompressed QOI length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `16` | `verified` | Bit shift (>>16) writing byte 1 of 4-byte BE uncompressed QOI length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `24` | `verified` | Bit shift (>>24) writing MSB of 4-byte BE uncompressed QOI length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `3` | `verified` | Byte offset 3 (LSB) of 4-byte BE uncompressed QOI length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `4` | `verified` | LZFSE compressed payload starts at offset 4 after 4-byte length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeBGRA32ToQOILZFSE.written` | `8` | `verified` | Bit shift (>>8) writing byte 2 of 4-byte BE uncompressed QOI length prefix |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeCGImageToQOILZFSE` | `4` | `verified` | Divides 64MB maxDecodedBytes by 4 B/px to cap image at 16M pixels |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeCGImageToQOILZFSE.bpr` | `4` | `verified` | 4 bytes/pixel BGRA32 row stride (w * 4) for CGImage rasterization buffer |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodeCGImageToQOILZFSE.drawn` | `8` | `verified` | 8 bits/component for sRGB BGRA32 CGContext rasterization |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.encodePixelBufferBGRA32ToQOILZFSE` | `4` | `verified` | 4 bytes/pixel BGRA32 stride check ensuring bpr >= (x0 + w) * 4 |
| `macos/Sources/JustRemoteCore/FrameCodec.swift` | `QOICodec.maxDecodedBytes` | `64000000` | `verified` | 64MB (~16M pixels, >5K) safety cap preventing OOM in QOI buffer allocation |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.alignedTargetSize` | `16` | `verified` | Min 16 px width/height required by VideoToolbox H.264/HEVC encoders |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.alignedTargetSize` | `3` | `verified` | Bitmask ~3 aligns dimensions to multiples of 4 for YUV 4:2:0 HW alignment |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.applyRatePropertiesLocked` | `10000000` | `verified` | 10 Mbps threshold: <10M sets AverageBitRate; >=10M uses VBR Quality+limit |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.compressionOutputCallback` | `0.05` | `verified` | 0.05 ms floor avoiding zero/negative encode latency telemetry |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.configureSessionLocked` | `60` | `verified` | VideoToolbox ExpectedFrameRate=60 fps hint for hardware rate control |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.nalHeaderLength` | `4` | `verified` | Default 4-byte AVCC/HVCC length-prefixed NALU header (ISO 14496-15) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `0x1F` | `verified` | H.264 5-bit nal_unit_type mask (ITU-T H.264 Table 7-1) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `19` | `verified` | HEVC NALU type 19 = IDR_W_RADL keyframe (ITU-T H.265 Table 7-1) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `192` | `verified` | Extra 192B buffer reserve for Annex-B start codes & VPS/SPS/PPS headers |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `20` | `verified` | HEVC NALU type 20 = IDR_N_LP keyframe (ITU-T H.265 Table 7-1) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `21` | `verified` | HEVC NALU type 21 = CRA_NUT random-access keyframe (ITU-T H.265 Table 7-1) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `5` | `verified` | H.264 NALU type 5 = IDR coded slice keyframe (ITU-T H.264 Table 7-1) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild` | `8` | `verified` | 8-bit shift decoding big-endian AVCC/HVCC NALU length prefix bytes |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.convertSampleBufferToAnnexB.parseAndBuild.nalType` | `0x3F` | `verified` | HEVC 6-bit nal_unit_type mask (byte0>>1)&0x3F (ITU-T H.265 7.3.1.2) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.dataRateLimitBytesPerSecond` | `2.5` | `verified` | 2.5x peak burst headroom multiplier for VideoToolbox DataRateLimits |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.dataRateLimitBytesPerSecond` | `8.0` | `verified` | Bits-per-byte divisor (bps/8.0) for VideoToolbox byte-rate limit |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.dataRateLimitBytesPerSecond.idrBurst` | `0.30` | `verified` | 0.30 B/px (~2.4 bpp) IDR burst floor keeping keyframes sharp on desktop |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode` | `120` | `verified` | 120 ms synchronous VT encode semaphore timeout preventing stall deadlock |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode` | `16` | `verified` | Min 16 px codec dimension & 16 ms (~60 fps) minimum PTS step for VT |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode` | `200` | `verified` | 200 ms max inter-frame PTS step so idle gaps don't skew VT rate control |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode.desiredRate` | `0.35` | `verified` | Lower clamp (0.35) on VideoToolbox Quality preserving text legibility |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode.desiredRate` | `0.98` | `verified` | Upper clamp (0.98) on VideoToolbox Quality avoiding runaway bitrate |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.encode.status` | `16` | `verified` | Nominal 16 ms (~60 fps) CMTime frame duration passed to VT encode |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.minLegibleBitrateBps` | `0.80` | `verified` | 0.80 bps/pixel minimum legible desktop text bitrate scaling factor |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.minLegibleBitrateBps` | `2500000` | `verified` | 2.5 Mbps upper cap on pixel-scaled minimum legible bitrate floor |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.minLegibleBitrateBps` | `400000` | `verified` | 400 kbps lower bound on minimum legible bitrate for small capture targets |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.prepareFullRangeSRGBPixelBufferLocked` | `3` | `verified` | Triple-buffered CVPixelBufferPool min count (3) for capture/encode overlap |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.probeHardwareHEVCProfile` | `64` | `verified` | Minimal 64x64 probe size for fast VideoToolbox HW HEVC profile check |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.startCode` | `0x00` | `verified` | Leading 0x00 bytes of 4-byte Annex-B start code [00 00 00 01] (H.264/HEVC) |
| `macos/Sources/JustRemoteCore/HardwareVideoEncoder.swift` | `HardwareVideoEncoder.startCode` | `0x01` | `verified` | Final 0x01 byte of 4-byte Annex-B start code [00 00 00 01] (H.264/HEVC) |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.axTimeoutSeconds` | `0.08` | `verified` | 80 ms AXIPC messaging timeout preventing hung apps from stalling probes |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.clickFrameTolerance` | `8` | `verified` | 8 pt bounding-box expansion tolerance for click-to-field hit validation |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.maxHitClimbDepth` | `8` | `verified` | Max 8 ancestor hops climbing AX tree from leaf hit to editable container |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.maxTrackedManualAXPIDs` | `64` | `verified` | Cap on per-PID cache tracking one-shot AXManualAccessibility wake attempts |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.oversizedContainerHeight` | `400` | `verified` | 400 pt height threshold flagging oversized containers for strict hit check |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.readTopmostVisibleWindowBundleID` | `0.01` | `verified` | Skips effectively invisible overlay windows (alpha <= 0.01) in CGWindowList |
| `macos/Sources/JustRemoteCore/InputFocusProbe.swift` | `InputFocusProbe.readTopmostVisibleWindowBundleID` | `10` | `verified` | Skips tiny helper/sentinel windows (<10x10 pt) when finding topmost window |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector` | `0.1` | `verified` | Lower sanity bound (0.1s) on NSEvent.doubleClickInterval before 0.5s fallback |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.State.nextClickStreak` | `3` | `verified` | macOS click-state streak wraps after triple-click (3 -> 1) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.click.count` | `3` | `verified` | Clamps explicit multi-click count to macOS triple-click maximum (3) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.hidEventPaceUs` | `4000` | `verified` | 4ms HID inter-event pacing so macOS/apps do not drop or reorder keystrokes |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.hidPhaseSettleUs` | `12000` | `verified` | 12ms HID phase settle delay between delete/text/submit and password keys |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.keyCombo` | `3` | `verified` | 3x hidPhaseSettleUs (36ms) hold for standalone modifier taps to register |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.maxClipboardBytes` | `256` | `verified` | 256 KiB (256*1024) UTF-8 text clipboard sync limit capping memory/IPC load |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.multiClickMaxDistancePoints` | `10.0` | `verified` | 10pt spatial tolerance chaining rapid clicks into double/triple-click |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.scroll.cDX` | `2400` | `verified` | Clamps per-event pixel scroll delta to [-2400, 2400] against gesture spikes |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `InputInjector.splitIntoUnicodeTokens.limit` | `20` | `verified` | macOS CGEvent.keyboardSetUnicodeString hard limit of 20 UTF-16 units/event |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `KeyCodeMapper.asciiKeyChord` | `0x20` | `verified` | ASCII printable lower bound 0x20 (space) for hardware key-chord mapping |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `KeyCodeMapper.asciiKeyChord` | `0x7E` | `verified` | ASCII printable upper bound 0x7E ("~") for hardware key-chord mapping |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `KeyModifiers.shift` | `3` | `verified` | Bit 3 (1<<3) of KeyModifiers OptionSet bitmask for Shift |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `RemoteMomentumScrollPhase` | `3` | `verified` | CoreGraphics CGMomentumScrollPhase.end rawValue (3) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `RemoteScrollPhase` | `128` | `verified` | CoreGraphics CGScrollPhase.mayBegin rawValue (128 = 0x80) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `RemoteScrollPhase` | `4` | `verified` | CoreGraphics CGScrollPhase.ended rawValue (4) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `RemoteScrollPhase` | `8` | `verified` | CoreGraphics CGScrollPhase.cancelled rawValue (8) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `injectPrompt.deletes` | `512` | `verified` | Caps prompt-diff backspace burst at 512 deletes (~2s max at 4ms HID pace) |
| `macos/Sources/JustRemoteCore/InputInjector.swift` | `recordInternalClipboardChangeCount` | `64` | `verified` | 64-entry ring buffer of own pasteboard changeCounts avoiding echo loops |
| `macos/Sources/JustRemoteCore/MacOSWindowingHelpers.swift` | `MacOSWindowing.displayMetrics.scale` | `10.0` | `verified` | Rounds display pixel/logical scale factor to 1 decimal place (*10 / 10) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.fetchTailscaleStatus.data` | `25` | `verified` | 25 ms poll interval awaiting tailscale status --json subprocess exit |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.fetchTailscaleStatus.data` | `50` | `verified` | 50 ms grace period after SIGTERM before escalating to SIGKILL |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isLinkLocal` | `0xA9FE0000` | `verified` | RFC 3927 IPv4 link-local network 169.254.0.0/16 (0xA9FE0000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isLinkLocal` | `0xFFFF0000` | `verified` | /16 IPv4 subnet mask (255.255.0.0) for RFC 3927 link-local range |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isLoopback` | `0x7F000000` | `verified` | RFC 1122 IPv4 loopback network 127.0.0.0/8 (0x7F000000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isLoopback` | `0xFF000000` | `verified` | /8 IPv4 subnet mask (255.0.0.0) for RFC 1122 loopback range |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0x0A000000` | `verified` | RFC 1918 Class A private IPv4 network 10.0.0.0/8 (0x0A000000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0xAC100000` | `verified` | RFC 1918 Class B private IPv4 network 172.16.0.0/12 (0xAC100000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0xC0A80000` | `verified` | RFC 1918 Class C private IPv4 network 192.168.0.0/16 (0xC0A80000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0xFF000000` | `verified` | /8 IPv4 subnet mask (255.0.0.0) for RFC 1918 10.0.0.0/8 |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0xFFF00000` | `verified` | /12 IPv4 subnet mask (255.240.0.0) for RFC 1918 172.16.0.0/12 |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isRFC1918Private` | `0xFFFF0000` | `verified` | /16 IPv4 subnet mask (255.255.0.0) for RFC 1918 192.168.0.0/16 |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isTailscaleCGNAT` | `0x64400000` | `verified` | RFC 6598 CGNAT / Tailscale IPv4 network 100.64.0.0/10 (0x64400000) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.isTailscaleCGNAT` | `0xFFC00000` | `verified` | /10 IPv4 subnet mask (255.192.0.0) for RFC 6598 100.64.0.0/10 |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.normalizeIPAddress` | `7` | `verified` | Exact length (7 chars) of RFC 4291 IPv4-mapped IPv6 prefix "::ffff:" |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.parseIPv4` | `4` | `verified` | Standard dotted-quad IPv4 address has exactly 4 decimal octets |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.parseIPv4` | `8` | `verified` | 8-bit left shift packing 4 IPv4 octets into host-order UInt32 |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.resolveInterfaceMACAddress` | `6` | `verified` | IEEE 802 MAC-48 hardware address length = 6 bytes (sdl_alen == 6) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.resolveInterfaceMACAddress.bytes` | `6` | `verified` | Reads 6 bytes of IEEE 802 MAC-48 address from BSD sockaddr_dl |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.resolveInterfaceMACAddress.dataOffset` | `8` | `verified` | Fallback byte offset (8) of sdl_data in Darwin BSD sockaddr_dl struct |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.selectAddresses` | `20` | `verified` | Priority penalty (+20) deprioritizing non-RFC1918 IPs behind local LAN |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.selectAddresses.prio` | `10` | `verified` | Priority rank 10 for secondary en* interfaces (after en0=0, en1=5) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.selectAddresses.prio` | `5` | `verified` | Priority rank 5 for en1 interface (second after primary en0=0) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.selectAddresses.prio` | `50` | `verified` | Priority rank 50 for other non-en* interfaces (ahead of virtual 80) |
| `macos/Sources/JustRemoteCore/NetworkDiscovery.swift` | `NetworkDiscovery.selectAddresses.prio` | `80` | `verified` | Priority rank 80 deprioritizing bridge/utun/awdl virtual interfaces |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `0.28` | `verified` | Subtle dark-gray luminance (0.28) for privacy curtain unlock-hint subtitle |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `0.30` | `verified` | Subtle dark-gray luminance (0.30) for privacy curtain brand/lock icon tint |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `0.50` | `verified` | Muted mid-gray luminance (0.50) for privacy curtain title on black screen |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `10` | `verified` | 10 pt upward visual centering offset (-10) for privacy curtain stack |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `13` | `verified` | 13 pt macOS body font size for privacy curtain subtitle hint |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `17` | `verified` | 17 pt medium headline font size for privacy curtain title |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `18` | `verified` | 18 pt vertical spacing between privacy curtain logo and title |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `46` | `verified` | 46x46 pt brand/lock icon size on privacy curtain overlay |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainContentView` | `7` | `verified` | 7 pt vertical spacing between privacy curtain title and subtitle |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainController.makeCurtainWindow` | `0.996` | `verified` | Near-opaque alpha (0.996) keeping non-opaque compositing for SCK exclusion |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyCurtainController.rebuildCurtainWindows` | `60` | `verified` | 60 ms delay closing retired curtain windows avoiding display-change flicker |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyInputFilter.rapidEscapeCount` | `5` | `verified` | 5 rapid Escape presses within 2s triggering local emergency privacy unlock |
| `macos/Sources/JustRemoteCore/PrivacyCurtainController.swift` | `PrivacyInputFilter.remoteEventMagicTag` | `0x4A524D54` | `verified` | ASCII "JRMT" magic eventSourceUserData tag marking remote injected input |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `ClientControlMessage.parse.deletes` | `512` | `verified` | Caps promptInject synthetic backspace burst (deleteCount) at 512 chars |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol` | `1440` | `verified` | Headless fallback logical display width (1440x900 standard MacBook aspect) |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol` | `900` | `verified` | Headless fallback logical display height (1440x900 standard MacBook aspect) |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.binaryHeaderSize` | `32` | `verified` | Fixed 32-byte JR binary frame header size per docs/PROTOCOL.md |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.defaultPort` | `9876` | `verified` | Default JustRemote HTTP/WebSocket/QUIC listener port (9876) per PROTOCOL.md |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.fileTransferChunkBytes` | `512` | `verified` | 512 KiB (512*1024) chunk size for file drop/fetch transfers per PROTOCOL.md |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.magicBytes` | `0x4A` | `verified` | ASCII "J" byte 0 of 2-byte "JR" binary frame magic header |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.magicBytes` | `0x52` | `verified` | ASCII "R" byte 1 of 2-byte "JR" binary frame magic header |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.maxClipboardImageBytes` | `6` | `verified` | 6 MiB (6*1024*1024) max clipboard image sync payload size |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `JustRemoteProtocol.maxFileTransferBytes` | `50` | `verified` | 50 MiB (50*1024*1024) max file drop/fetch transfer size per PROTOCOL.md |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `ViewportRect` | `0.99` | `verified` | Normalized viewport width/height < 0.99 threshold detecting zoomed state |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `ViewportRect.clamped` | `0.001` | `verified` | Min 0.001 normalized viewport width/height preventing zero-area crop |
| `macos/Sources/JustRemoteCore/ProtocolModels.swift` | `ViewportRect.clamped.cx` | `0.999` | `verified` | Max 0.999 normalized origin (x,y) leaving >=0.001 span within [0,1] |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager` | `0x01` | `verified` | Sets LSB on serial[0] ensuring non-zero X.509 certificate serial number |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager` | `0x7F` | `verified` | Clears MSB on serial[0] ensuring positive DER INTEGER (RFC 5280 4.1.2.2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.alg` | `10045` | `verified` | ANSI X9.62 OID arc 10045 in ecdsa-with-SHA256 (1.2.840.10045.4.3.2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.alg` | `3` | `verified` | OID arc 3 (ecdsa-with-SHA2) in ecdsa-with-SHA256 (1.2.840.10045.4.3.2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.alg` | `4` | `verified` | OID arc 4 (signatures) in ecdsa-with-SHA256 (1.2.840.10045.4.3.2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.alg` | `840` | `verified` | US country OID arc 840 in ecdsa-with-SHA256 (1.2.840.10045.4.3.2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.certData` | `0x00` | `verified` | ASN.1 DER BIT STRING leading 0x00 unused-bits octet for signatureValue |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.certData` | `0x03` | `verified` | ASN.1 DER universal tag 0x03 (BIT STRING) for X.509 signatureValue |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.cn` | `0x0C` | `verified` | ASN.1 DER universal tag 0x0C (UTF8String) for X.509 CN "JustRemote" |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.cn` | `3` | `verified` | OID arc 3 (commonName) in X.500 id-at-commonName (2.5.4.3) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.cn` | `4` | `verified` | OID arc 4 (attributeType) in X.500 id-at-commonName (2.5.4.3) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.cn` | `5` | `verified` | OID arc 5 (directoryServices) in X.500 id-at-commonName (2.5.4.3) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derInt` | `0x02` | `verified` | ASN.1 DER universal tag 0x02 (INTEGER) per ITU-T X.690 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derInt` | `0x80` | `verified` | MSB sign-bit mask 0x80 for DER positive INTEGER padding (ITU-T X.690) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID` | `0x06` | `verified` | ASN.1 DER universal tag 0x06 (OBJECT IDENTIFIER) per ITU-T X.690 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID` | `0x7F` | `verified` | 7-bit mask 0x7F for ASN.1 DER base-128 OID subidentifier VLQ (X.690 8.19) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID` | `0x80` | `verified` | Continuation MSB 0x80 for ASN.1 DER base-128 OID VLQ encoding (X.690) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID` | `7` | `verified` | 7-bit right shift for ASN.1 DER base-128 OID subidentifier VLQ (X.690) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID.out` | `40` | `verified` | ASN.1 DER X.690 8.19.4 first-octet OID encoding (40 * arc0 + arc1) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derOID.tmp` | `0x7F` | `verified` | 7-bit mask extracting final septet of DER OID subidentifier (X.690) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derSeq` | `0x30` | `verified` | ASN.1 DER universal constructed tag 0x30 (SEQUENCE) per ITU-T X.690 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derSet` | `0x31` | `verified` | ASN.1 DER universal constructed tag 0x31 (SET) per ITU-T X.690 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derTLV` | `0x80` | `verified` | ASN.1 DER short-form length limit (<128) & long-form MSB 0x80 (X.690) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derTLV` | `0xFF` | `verified` | 8-bit octet mask extracting base-256 bytes of ASN.1 DER long-form length |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derTLV` | `8` | `verified` | 8-bit right shift encoding base-256 octets of ASN.1 DER long-form length |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.derUTCTime` | `0x17` | `verified` | ASN.1 DER universal tag 0x17 (UTCTime yyMMddHHmmssZ, RFC 5280 4.1.2.5.1) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0x01` | `verified` | ASN.1 DER universal tag 0x01 (BOOLEAN) for X.509 extension critical flag |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0x03` | `verified` | ASN.1 DER universal tag 0x03 (BIT STRING) for X.509 KeyUsage bitmask |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0x04` | `verified` | ASN.1 DER universal tag 0x04 (OCTET STRING) wrapping X.509 extnValue |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0x07` | `verified` | KeyUsage BIT STRING unused-bits=7 (1 active bit: digitalSignature) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0x80` | `verified` | KeyUsage bit 0 (0x80 = digitalSignature) per RFC 5280 Section 4.2.1.3 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0xA3` | `verified` | X.509 v3 TBSCertificate explicit context tag [3] (0xA3) for extensions |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `0xFF` | `verified` | ASN.1 DER canonical BOOLEAN TRUE (0xFF) marking extensions critical |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `15` | `verified` | OID arc 15 (keyUsage) in id-ce-keyUsage (2.5.29.15, RFC 5280 4.2.1.3) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `19` | `verified` | OID arc 19 (basicConstraints) in 2.5.29.19 (RFC 5280 4.2.1.9) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `29` | `verified` | OID arc 29 (id-ce certificate extensions) in 2.5.29.* (RFC 5280) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `3` | `verified` | OID arc 3 (id-kp key purpose) in id-kp-serverAuth (1.3.6.1.5.5.7.3.1) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `37` | `verified` | OID arc 37 (extKeyUsage) in 2.5.29.37 (RFC 5280 4.2.1.12) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `5` | `verified` | OID arc 5 in 2.5.29.* (id-ce) and 1.3.6.1.5.5.7.3.1 (security/mechanisms) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `6` | `verified` | OID arc 6 (dod) in id-kp-serverAuth (1.3.6.1.5.5.7.3.1, RFC 5280) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.exts` | `7` | `verified` | OID arc 7 (id-pkix) in id-kp-serverAuth (1.3.6.1.5.5.7.3.1, RFC 5280) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.keyAttrs` | `256` | `verified` | NIST P-256 (secp256r1) EC private key bit size for kSecAttrKeySizeInBits |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.serial` | `8` | `verified` | 8-byte (64-bit) random X.509 serial number (RFC 5280 <=20 octets) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `0x00` | `verified` | ASN.1 DER BIT STRING leading 0x00 unused-bits octet for subjectPublicKey |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `0x03` | `verified` | ASN.1 DER universal tag 0x03 (BIT STRING) for X.509 subjectPublicKey |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `10045` | `verified` | ANSI X9.62 OID arc 10045 in id-ecPublicKey & secp256r1 (1.2.840.10045.*) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `3` | `verified` | OID arc 3 (curves) in secp256r1 (1.2.840.10045.3.1.7, RFC 5480) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `7` | `verified` | OID arc 7 (prime256v1/P-256) in 1.2.840.10045.3.1.7 (RFC 5480) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.spki` | `840` | `verified` | US country OID arc 840 in id-ecPublicKey & secp256r1 (1.2.840.10045.*) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.tbs` | `0xA0` | `verified` | X.509 v3 TBSCertificate explicit context tag [0] (0xA0) for version=v3 |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.validity` | `3600` | `verified` | 1-hour (-3600s) notBefore backdate tolerating client/host clock skew |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.validity` | `365` | `verified` | 365-day ephemeral self-signed TLS 1.3 cert notAfter lifetime |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICCertificateManager.validity` | `86400` | `verified` | Seconds per day (86400) computing 365-day X.509 certificate validity |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession` | `12` | `verified` | Control queue depth >=12 flags isOutboundQueueSaturated for file pacing |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession.close` | `1008` | `verified` | Close code 1008 (policy violation/host kick) sends quicClose before close |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession.close` | `250` | `verified` | 250 ms fallback timer ensuring QUIC teardown if quicClose send stalls |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession.close` | `4001` | `verified` | App close code 4001 (auth rejected/token revoked) sends quicClose first |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession.close` | `4029` | `verified` | App close code 4029 (auth rate-limited, mirrors HTTP 429) sends quicClose |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICClientSession.sendText.immediate` | `128` | `verified` | Bounds QUIC pending control queue at 128 items under backpressure |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer` | `0.25` | `verified` | 0.25s floor on authTimeoutSeconds preventing zero/negative auth timer |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.handleAuthResponse` | `128` | `verified` | Upper bound (128 chars) on quicAuth.clientNonce length preventing abuse |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.handleAuthResponse` | `16` | `verified` | Lower bound (16 chars >= 64-bit hex) on quicAuth.clientNonce entropy |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.handleAuthResponse` | `4001` | `verified` | App auth error code 4001 for invalid quicAuth or token proof mismatch |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.handleAuthResponse` | `4029` | `verified` | App auth error code 4029 for per-IP rate-limited QUIC auth attempts |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.handleAuthResponse` | `64` | `verified` | Exact 64 hex-char length of HMAC-SHA256 quicAuth.proof (32B * 2) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.startListener` | `16` | `verified` | QUIC initialMaxStreamsBidirectional=16 (4 streams + reconnect headroom) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.startListener` | `16000000` | `verified` | QUIC connection initialMaxData=16 MB flow-control window (RFC 9000) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.startListener` | `30000` | `verified` | QUIC idleTimeout=30000 ms (30s) connection liveness timeout (RFC 9000) |
| `macos/Sources/JustRemoteCore/QUICServer.swift` | `QUICServer.startListener` | `4000000` | `verified` | QUIC per-stream local/remote initialMaxStreamData=4 MB window (RFC 9000) |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.FrameKind.binaryJR` | `0x02` | `verified` | QUIC wire frame kind 0x02 for JR binary frame payloads |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.FrameKind.textJSON` | `0x01` | `verified` | QUIC wire frame kind 0x01 for UTF-8 JSON control messages |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.StreamRole.audio` | `0x04` | `verified` | QUIC stream preamble byte 0x04 identifying dedicated Audio stream |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.StreamRole.control` | `0x01` | `verified` | QUIC stream preamble byte 0x01 identifying dedicated Control stream |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.StreamRole.crisp` | `0x03` | `verified` | QUIC stream preamble byte 0x03 identifying dedicated Crisp/File stream |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.StreamRole.video` | `0x02` | `verified` | QUIC stream preamble byte 0x02 identifying dedicated Video stream |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.decodeHeader` | `4` | `verified` | Byte offset 4 of 5-byte QUIC frame header holding FrameKind byte |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.decodeHeader.len` | `16` | `verified` | 16-bit shift decoding byte 1 of 32-bit big-endian QUIC payload length |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.decodeHeader.len` | `24` | `verified` | 24-bit shift decoding byte 0 (MSB) of 32-bit big-endian QUIC payload len |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.decodeHeader.len` | `3` | `verified` | Byte offset 3 (LSB) of 4-byte big-endian QUIC payload length |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.decodeHeader.len` | `8` | `verified` | 8-bit shift decoding byte 2 of 32-bit big-endian QUIC payload length |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `0xFF` | `verified` | 8-bit byte mask extracting octets of 32-bit big-endian QUIC payload len |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `16` | `verified` | 16-bit right shift encoding byte 1 of 32-bit big-endian QUIC payload len |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `24` | `verified` | 24-bit right shift encoding byte 0 (MSB) of 32-bit BE QUIC payload len |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `3` | `verified` | Byte offset 3 (LSB) of 4-byte big-endian QUIC payload length in header |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `4` | `verified` | Byte offset 4 of 5-byte QUIC frame header storing FrameKind rawValue |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.encodeHeader` | `8` | `verified` | 8-bit right shift encoding byte 2 of 32-bit big-endian QUIC payload len |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.fileChunkPacingNanoseconds` | `0.12` | `verified` | Scales 512 KiB file-chunk pacing delay to 12% of measured RTT (2-12 ms) |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.fileChunkPacingNanoseconds` | `12.0` | `verified` | 12 ms upper clamp on RTT-adaptive inter-chunk file pacing delay |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.fileChunkPacingNanoseconds` | `15000000` | `verified` | 15 ms (15,000,000 ns) backoff delay when outbound queue is saturated |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.fileChunkPacingNanoseconds.rtt` | `12.0` | `verified` | Default 12 ms assumed RTT when live RTT measurement is unavailable |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.headerSize` | `5` | `verified` | 5-byte QUIC app frame header: 4B BE UInt32 payload length + 1B FrameKind |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.hexEncode` | `0x0F` | `verified` | 4-bit low-nibble mask (byte & 0x0F) for lowercase hex encoding |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.hexEncode` | `4` | `verified` | 4-bit right shift (byte >> 4) extracting high nibble for hex encoding |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.hexEncode` | `64` | `verified` | Pre-allocates 64-char buffer matching SHA-256 hex digest length (32B*2) |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.isValidCertSHA256Hex` | `64` | `verified` | SHA-256 cert fingerprint hex length = 64 ASCII hex chars (32 bytes) |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.maxPayloadBytes` | `16000000` | `verified` | 16 MB max single QUIC application frame length guarding against OOM DoS |
| `macos/Sources/JustRemoteCore/QUICWire.swift` | `QUICFraming.receiveChunkBytes` | `65536` | `verified` | 64 KiB QUIC minimumIncompleteLength batching reads to avoid per-packet wakeup storms |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController` | `24000000` | `verified` | 24 Mbps starting bitrate for LAN and Tailscale direct routes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController` | `6000000` | `verified` | 6 Mbps conservative starting bitrate for Tailscale DERP relayed routes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.ResolutionTier` | `1440` | `verified` | Compact tier videoMaxLongEdge (1440px) for constrained/DERP links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.ResolutionTier` | `1920` | `verified` | High tier videoMaxLongEdge (1920px / 1080p) for mid-bandwidth links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.ResolutionTier` | `2880` | `verified` | Ultra tier videoMaxLongEdge (2880px / ~3K) for fast WAN/Tailscale direct |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.ResolutionTier` | `3840` | `verified` | Native tier videoMaxLongEdge (3840px / 4K) for high-bandwidth low-RTT LAN |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.ResolutionTier.native` | `3` | `verified` | Comparable enum rawValue 3 for highest tier (compact=0..native=3) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.backOff` | `3` | `verified` | Numerator of 3/4 (0.75x) AIMD multiplicative bitrate backoff factor |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.backOff` | `4` | `verified` | Denominator of 3/4 (0.75x) AIMD multiplicative bitrate backoff factor |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `0.10` | `verified` | Crisp JPEG quality ramp span (+0.10, from 0.86 to 0.96 max quality) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `0.86` | `verified` | Baseline crisp JPEG fallback quality (0.86) at <=1.5 Mbps links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `10500000` | `verified` | Bitrate span 10.5 Mbps (1.5..12.0 Mbps) ramping crisp JPEG quality 0.86->0.96 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `110000` | `verified` | 110KB floor for micro-dirty lossless patch byte budget on low bitrate links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `1500000` | `verified` | 1.5 Mbps lower anchor for ramping crisp JPEG quality above baseline 0.86 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `48` | `verified` | Divisor 48 (=8*6) sizing micro-patch budget to ~1/6s wire time (bps/8/6) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile` | `600000` | `verified` | 600KB ceiling on micro-dirty lossless patch size to keep latency bounded |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.budgetSec` | `0.35` | `verified` | 0.35s minimum crisp tile transfer-time budget at <=1.5 Mbps links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.budgetSec` | `1.15` | `verified` | Crisp transfer-time budget ramp span (+1.15s, from 0.35s to 1.50s max) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.budgetSec` | `1500000` | `verified` | 1.5 Mbps lower anchor for ramping crisp transfer-time budget 0.35s->1.50s |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.budgetSec` | `8500000` | `verified` | 8.5 Mbps span (1.5..10.0 Mbps) ramping crisp transfer-time budget to 1.50s |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.crispLongEdge` | `1500000` | `verified` | 1.5 Mbps lower anchor for ramping crisp tile long edge 1600->3840px |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.crispLongEdge` | `16` | `verified` | 16px macroblock/tile alignment rounding for crispLongEdge |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.crispLongEdge` | `1600.0` | `verified` | 1600px minimum crisp tile long edge at <=1.5 Mbps links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.crispLongEdge` | `2240.0` | `verified` | Crisp long-edge ramp span (+2240px, 1600+2240=3840px 4K ceiling) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.crispLongEdge` | `4500000` | `verified` | 4.5 Mbps span (1.5..6.0 Mbps) ramping crisp long edge from 1600 to 3840px |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.pngBudget` | `120000` | `verified` | 120KB minimum crisp lossless byte budget even on very slow links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.pngBudget` | `8.0` | `verified` | 8 bits/byte converting bitrateBps * budgetSec to crisp byte budget |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.pngBudget` | `8000000` | `verified` | 8MB upper cap on single crisp lossless frame payload size |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.targetBitrate` | `100` | `verified` | Percentage denominator (15/100 = +15% bitrate boost in .crisp quality mode) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.targetBitrate` | `15` | `verified` | Percentage numerator (+15% target bitrate boost in .crisp quality mode) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `0.02` | `verified` | +0.02 VideoToolbox quality boost when user selects .crisp quality mode |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `0.24` | `verified` | VideoToolbox quality ramp span (+0.24, from 0.72 to 0.96 across 4..36 Mbps) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `0.72` | `verified` | Baseline VideoToolbox quality (0.72) at <=4 Mbps target bitrate |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `0.97` | `verified` | Upper clamp (0.97) on VideoToolbox quality avoiding near-lossless spikes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `32000000` | `verified` | 32 Mbps span (4..36 Mbps) ramping VideoToolbox quality from 0.72 to 0.96 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.encodingProfile.vtQuality` | `4000000` | `verified` | 4 Mbps lower anchor for ramping VideoToolbox quality above 0.72 baseline |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.maxBitrateBps` | `60000000` | `verified` | 60 Mbps adaptive bitrate ceiling (4K60 HEVC/H.264 LAN headroom cap) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.minBitrateBps` | `10` | `verified` | 16:10 Mac display aspect numerator estimating tier pixel area for min bitrate |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.minBitrateBps` | `16` | `verified` | 16:10 Mac display aspect denominator estimating tier pixel area for min bitrate |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.owdThresholdMs` | `0.15` | `verified` | 15% of baseline RTT scaling OWD queue-buildup threshold on higher-RTT links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.owdThresholdMs` | `25.0` | `verified` | 25ms minimum OWD queue-delay floor avoiding false backoff on low-RTT LAN |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.owdThresholdMs` | `3.5` | `verified` | 3.5x OWD jitter margin preventing wireless jitter from triggering backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.recordMeasuredTransfer` | `2.5` | `verified` | 2.5x baseline RTT spike multiplier gating crisp-ACK transfer backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.recordMeasuredTransfer` | `250.0` | `verified` | 250ms minimum RTT floor before slow crisp transfer triggers bitrate backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.recordMeasuredTransfer` | `3` | `verified` | Numerator of 3/4 ratio: backoff if measured transfer <75% of target bitrate |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.recordMeasuredTransfer` | `4` | `verified` | Denominator of 3/4 ratio: backoff if measured transfer <75% of target bitrate |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.recordMeasuredTransfer.step` | `5` | `verified` | +20% (bitrateBps/5) additive probe step once above recoveryTargetBps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `0.04` | `verified` | Slow upward EMA alpha (0.04) keeping baselineRTTMs anchored near min RTT |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `0.3` | `verified` | Fast downward EMA alpha (0.3) tracking improved RTT into baselineRTTMs |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `0.6` | `verified` | 60% of owdThresholdMs gating risingDelay to pause probing before full backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `120` | `verified` | 120ms RTT threshold above which >1 frame-time jump marks risingDelay |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `120.0` | `verified` | 120ms minimum absolute RTT floor for severeRTTSpike immediate backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `15.0` | `verified` | 15ms min queue-delay floor for risingDelay to pause upward bitrate probing |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `2.5` | `verified` | 2.5x baseline RTT multiplier defining severeRTTSpike for immediate backoff |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `4.0` | `verified` | 4.0s dwell hysteresis before switching resolutionTier to prevent oscillation |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `5` | `verified` | +20% (bitrateBps/5) AIMD probe increment per 2s healthy streak |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update` | `60.0` | `verified` | One 60fps frame period (1000/60=16.7ms) RTT jump threshold for risingDelay |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.consumingBudget` | `3` | `verified` | Numerator of 3/5 (60%) delivery utilization required before probing bitrate up |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.consumingBudget` | `5` | `verified` | Denominator of 3/5 (60%) delivery utilization required before probing up |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.deliveryDeficit` | `4` | `verified` | Numerator of 4/5 (80%) threshold detecting delivery-limited bitrate deficit |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.deliveryDeficit` | `5` | `verified` | Denominator of 4/5 (80%) threshold detecting delivery-limited bitrate deficit |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.desiredTier` | `10000000` | `verified` | 10 Mbps min bitrate threshold to qualify for .ultra (2880px) resolution tier |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.desiredTier` | `20000000` | `verified` | 20 Mbps min bitrate threshold to qualify for .native (3840px) resolution tier |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.desiredTier` | `45.0` | `verified` | 45ms max RTT ceiling to qualify for .native (3840px) resolution tier |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.desiredTier` | `5000000` | `verified` | 5 Mbps min bitrate threshold to qualify for .high (1920px) resolution tier |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `AdaptiveLinkController.update.desiredTier` | `80.0` | `verified` | 80ms max RTT ceiling to qualify for .ultra (2880px) resolution tier |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.State.round1` | `10.0` | `verified` | Scale factor 10.0 rounding telemetry metrics (FPS/encodeMs/crispMs) to 0.1 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `0.25` | `verified` | 250ms max gap between consecutive elevated-OWD ACKs confirming buildup |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `0.6` | `verified` | 60% of owdThresholdMs tracking pre-congestion queue delay for risingDelay |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `10.0` | `verified` | 10.0s sliding OWD baseline window resetting minOWDOffsetUs for clock drift |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `15.0` | `verified` | 15ms queue-delay floor recording intervalMaxQueueDelayMs for risingDelay |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `16.0` | `verified` | RFC 3550 RTP jitter estimator gain 1/16: J += (abs(D) - J) / 16 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `5.0` | `verified` | 5.0s OWD window midpoint (10s/2) & +5ms RTT sanity margin against clock jumps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `5000.0` | `verified` | 5000ms (5s) outlier cap rejecting bogus OWD queue-delay and jitter spikes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck` | `64000` | `verified` | 64KB min crisp payload size for reliable throughput measurement on ACK |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck.est` | `8` | `verified` | 8 bits/byte converting crisp payload bytes/sec to estimated link bps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.handleAck.sec` | `0.015` | `verified` | 15ms min elapsed floor bounding crisp-ACK bitrate estimate against burst noise |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.recordEncodeFailure` | `3` | `verified` | 3 consecutive VT encode failures trigger codec fallback (444/422->HEVC->H.264) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.recordEncodeSuccess` | `4000000` | `verified` | 4 Mbps recovery hysteresis clearing codec fallback (matches resolvedVideoCodec) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.recordInputCrispDelayMs` | `35` | `verified` | 35ms fast-flush crisp delay once continuous input coalescing hits maxCoalesceMs |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.registerCrispInFlight` | `10.0` | `verified` | 10.0s stale-entry expiry pruning un-ACKed inFlightCrisp entries on register |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.registerCrispInFlight` | `64000` | `verified` | 64KB min crisp payload tracked in inFlightCrisp for bandwidth estimation |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.registerCrispInFlight` | `8` | `verified` | Max 8 in-flight crisp tracking slots bounding per-client memory |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.reserveDynamicFrameWithSkipped.wantsCrispPatch` | `0.15` | `verified` | 15% max screen-area ratio qualifying dirty rects for lossless micro-patch |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.sampleStats` | `8` | `verified` | 8 bits/byte converting windowByteCount/elapsed to measured bitrateKbps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.sampleStats.burstBps` | `0.05` | `verified` | 50ms min burst span floor preventing single-burst ACK bunching bps spikes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.sampleStats.burstBps` | `8` | `verified` | 8 bits/byte converting burstVideoBytes/duration to burst throughput bps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.sampleStats.wallBps` | `8` | `verified` | 8 bits/byte converting acknowledgedVideoBytes/dt to wall throughput bps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `ClientStreamTracker.shouldSendCursor` | `0.002` | `verified` | 0.2% normalized movement deadzone (~3px on 1500px) deduplicating cursor updates |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.applyVirtualDisplayAndAttachMirror` | `135` | `verified` | 135ms poll interval waiting for macOS WindowServer to register virtual display |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.applyVirtualDisplayAndAttachMirror.maxAttempts` | `5` | `verified` | 5 mirror-pin retries (~675ms) when resizing an existing virtual display |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.applyVirtualDisplayAndAttachMirror.maxAttempts` | `8` | `verified` | 8 mirror-pin retries (~1.08s) when creating a brand-new virtual display |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.dispatchKeyInFocusMode` | `220` | `verified` | 220ms delay after Escape in focus overlay before checking overlay dismissal |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.dispatchKeyInFocusMode` | `350` | `verified` | 350ms delay after Enter/Return in focus overlay for target app launch/focus |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.fitWindowWithScreenSettleRetry` | `120` | `verified` | 120ms base settle sleep after AX resize before querying settled window frame |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.fitWindowWithScreenSettleRetry` | `60` | `verified` | +60ms linear backoff per AX window-fit retry (120, 180, 240, 300ms) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.fitWindowWithScreenSettleRetry.maxAttempts` | `4` | `verified` | Up to 4 AX resize-settle retries when virtual display fits physical height |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.focusWindowInternal` | `4` | `verified` | 4pt logical size tolerance before expanding virtual display for chrome inset |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleClientDisconnected` | `180` | `verified` | 180ms WindowServer settle sleep after VD teardown before restoring window frames |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleFileFetchRequest.task` | `15000` | `verified` | 15s outbound-queue backpressure timeout aborting stalled clipboard file fetch |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleFileFetchRequest.task` | `25` | `verified` | 25ms backpressure poll interval waiting for outbound queue drain in file fetch |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleIncomingText` | `60` | `verified` | 60ms crisp-tile refresh delay after client changes qualityMode |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleIncomingText` | `8500000` | `verified` | 8.5MB base64 size guard covering 6MiB maxClipboardImageBytes * 4/3 (~8.39MB) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleIncomingText.isNonDragLeft` | `0.015` | `verified` | 1.5% normalized pointer displacement threshold distinguishing click vs drag |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSetVirtualDisplay` | `120` | `verified` | 120ms retry delay waiting for ScreenCaptureKit to expose new virtual display |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSetVirtualDisplay` | `4` | `verified` | 4px tolerance checking live virtual display 2x pixel dims before skipping work |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSetVirtualDisplay.attempts` | `10` | `verified` | 10 SCStream target-switch retries (~1.2s) after creating a new virtual display |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSetVirtualDisplay.attempts` | `6` | `verified` | 6 SCStream target-switch retries (~720ms) after resizing an existing VD |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSetVirtualDisplay.ready` | `4` | `verified` | 4pt/px tolerance verifying SCDisplay logical & 2x pixel dims match target |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSpotlightKeyInFocusMode` | `220` | `verified` | 220ms delay after Cmd+Space toggle before verifying Spotlight overlay dismissed |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleStreamInterrupted` | `140` | `verified` | 140ms WindowServer settle sleep after tearing down broken VD mirror |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.handleSystemOverlayAction` | `60` | `verified` | 60ms settle sleep after dismissing system overlay before restoring focus window |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.inFlightDynamicExpirySeconds` | `1.5` | `verified` | 1.5s minimum expiry window for un-ACKed in-flight dynamic frames |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.inFlightDynamicExpirySeconds` | `3.0` | `verified` | 3.0x RTT multiplier scaling in-flight frame expiry on high-latency links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.inFlightDynamicExpirySeconds` | `6.0` | `verified` | 6.0s maximum expiry cap for un-ACKed in-flight dynamic frames |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.maxInFlightDynamic` | `4` | `verified` | Minimum 4-frame in-flight BDP window absorbing encode+Wi-Fi jitter at 60fps on LAN |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.maxInFlightDynamic` | `60.0` | `verified` | 60fps frame rate in BDP formula ceil(60 * rtt / 1000) + 2 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.maxInFlightDynamic` | `8` | `verified` | Max 8 in-flight frames capping queue latency to ~133ms at 60fps |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.registerAndBroadcastFileOffer` | `4` | `verified` | Retains at most 4 recent Mac clipboard file offers to bound offer map |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispLimits` | `3840` | `verified` | Guarantees at least 3840px crisp detail ceiling when client viewport is zoomed |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs` | `20` | `verified` | 20ms faster crisp settle delay in .crisp quality mode (base - 20) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs` | `55` | `verified` | 55ms minimum crisp settle delay floor in .crisp quality mode |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs` | `60` | `verified` | 60ms fast initial crisp-up settle delay for the very first frame |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs.base` | `1.2` | `verified` | 1.2x RTT slope scaling crisp settle delay to avoid overlapping video ACKs |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs.base` | `160` | `verified` | 160ms maximum crisp settle delay cap on high-RTT links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs.base` | `60` | `verified` | 60ms minimum base crisp settle delay floor on low-RTT links |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs.base` | `60.0` | `verified` | 60ms zero-RTT intercept in crisp settle formula 60 + 1.2 * rtt |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedCrispSettleDelayMs.rtt` | `35.0` | `verified` | 35ms default RTT estimate when no RTT sample exists yet |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedVideoCodec` | `2500000` | `verified` | 2.5 Mbps lower threshold downgrading HEVC 4:4:4/4:2:2 to 4:2:0 HEVC |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedVideoCodec` | `4000000` | `verified` | 4.0 Mbps hysteresis threshold before upgrading back from 4:2:0 to 4:4:4/4:2:2 |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedVideoMaxLongEdge` | `1.25` | `verified` | 1.25x client physical px supersampling target when downscaling oversized source |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedVideoMaxLongEdge` | `1.35` | `verified` | 1.35x client physical px threshold before downscaling source video resolution |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.resolvedVideoMaxLongEdge` | `2880` | `verified` | 2880px floor when client-viewport downscaling protects Retina text legibility |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.sanitizedMicDriverErrorSummary` | `32` | `verified` | Truncates osascript exit diagnostic tag to 32 chars for safe log storage |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleAutoFollowFrontmostWindow` | `160` | `verified` | 160ms initial delay waiting for newly activated app window to appear on screen |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleAutoFollowFrontmostWindow` | `60` | `verified` | +60ms step per auto-follow poll attempt (160, 220, 280, 340, 400ms) |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleAutoFollowFrontmostWindow.maxAttempts` | `5` | `verified` | 5 poll attempts (~1.4s total) waiting for activated app window to materialize |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleClickInputFocusProbe` | `90` | `verified` | 90ms post-click delay before probing AX focused text-input element |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleCrispTile` | `4` | `verified` | Byte offset 4 (encoding) in 32-byte JR header checked for JPEG fallback logging |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleListenerRecovery` | `4` | `verified` | 4 exponential-backoff retries (300..2400ms) recovering WebSocket listener |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleOverlayDismissOnClick` | `550` | `verified` | 550ms post-click delay for Mission Control/Launchpad animation before refit |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleQUICRecovery` | `3` | `verified` | 3 exponential-backoff retries (300..1200ms) recovering QUIC listener |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleRecovery.delayMs` | `5000` | `verified` | 5000ms (5s) ceiling on exponential-backoff recovery sleep |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.scheduleVirtualDisplayMirrorHealthCheck` | `450` | `verified` | 450ms debounce after screen parameter change before verifying VD mirror health |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.sendDynamicFrame` | `0.15` | `verified` | 15% max screen-area ratio qualifying dirty rects for lossless micro-patch |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.sendDynamicFrame` | `60` | `verified` | 60ms fallback crisp-tile delay if a catch-up micro-patch exceeds budget/fails |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.sendDynamicFrame.maxBytes` | `320000` | `verified` | 320KB zoomed micro-patch byte floor preserving crispness while zoomed in |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.startBackgroundLoops` | `12000000000` | `verified` | 12s periodic network IP/Tailscale and TCC permission refresh interval |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.startBackgroundLoops` | `65000000` | `verified` | 65ms (~15.4Hz) NSCursor.currentSystem shape polling loop interval |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.startClipboardWatcherIfNeeded` | `700000000` | `verified` | 700ms NSPasteboard.changeCount poll interval detecting copied Mac files |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.startInputFocusPollingIfNeeded` | `750000000` | `verified` | 750ms AX focused-element poll interval tracking text-field focus changes |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.syncWindowBoundsIfNeeded.ok` | `0.12` | `verified` | 120ms (~8.3Hz) throttle on CGWindow bounds sync during mouse/scroll input |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.teardownVirtualDisplayAndRestorePhysicalDisplay` | `180` | `verified` | 180ms WindowServer settle sleep after VD disable before restoring windows |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.updateVirtualMicDriver` | `15` | `verified` | 15 poll attempts (3.0s total) waiting for coreaudiod to load/unload HAL driver |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.updateVirtualMicDriver` | `200` | `verified` | 200ms poll interval checking coreaudiod virtual mic driver reload status |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.waitForDisplayBoundsSettle` | `60` | `verified` | 60ms poll interval waiting for CGDisplayBounds and NSScreen.frame to settle |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.waitForDisplayBoundsSettle` | `8` | `verified` | 8 settle polls (~420ms max) waiting for CGDisplay/NSScreen bounds agreement |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.waitForDisplayBoundsSettle.cgOK` | `4` | `verified` | 4pt tolerance confirming CGDisplayBounds matches expected virtual display size |
| `macos/Sources/JustRemoteCore/RemoteEngine.swift` | `RemoteEngine.waitForDisplayBoundsSettle.nsOK` | `4` | `verified` | 4pt tolerance confirming NSScreen.frame matches expected virtual display size |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.attachMirrorAndPinHiDPIMode` | `4` | `verified` | 4pt/px tolerance verifying pinned CGDisplayMode matches requested 2x HiDPI |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.0600` | `verified` | sRGB/Rec.709 CIE 1931 blue primary y-chromaticity (0.0600) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.14` | `verified` | 0.14 mm/pt physical pitch (~181 ppi logical) enabling macOS 2x HiDPI modes |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.1500` | `verified` | sRGB/Rec.709 CIE 1931 blue primary x-chromaticity (0.1500) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.3000` | `verified` | sRGB/Rec.709 CIE 1931 green primary x-chromaticity (0.3000) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.3127` | `verified` | CIE D65 standard illuminant white point x-chromaticity (0.3127) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.3290` | `verified` | CIE D65 standard illuminant white point y-chromaticity (0.3290) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.3300` | `verified` | sRGB/Rec.709 CIE 1931 red primary y-chromaticity (0.3300) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.6000` | `verified` | sRGB/Rec.709 CIE 1931 green primary y-chromaticity (0.6000) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0.6400` | `verified` | sRGB/Rec.709 CIE 1931 red primary x-chromaticity (0.6400) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0x0100` | `verified` | Fixed virtual display EDID productID (0x0100) for stable macOS display profile |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `0x20260001` | `verified` | Fixed virtual display EDID serialNum (0x20260001) preserving display identity |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `3840` | `verified` | Max 2x Retina pixel framebuffer dimension (1920 maxLogicalDimension * 2) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `60.0` | `verified` | 60Hz virtual display refresh rate matching SCStream capture cadence |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.enableOrResize` | `80.0` | `verified` | 80mm minimum EDID physical dimension floor ensuring valid display geometry |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.findBestHiDPIMode.rank` | `3` | `verified` | Mode priority rank 3 (second-best): exact logical size + any HiDPI scale |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.findBestHiDPIMode.rank` | `4` | `verified` | Mode priority rank 4 (best): exact logical size AND exact 2x pixel size |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.maxLogicalDimension` | `1920` | `verified` | 1920pt max logical VD edge (=3840px at 2x Retina, 4K HW encode cap) |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.minLogicalDimension` | `380` | `verified` | 380pt min logical VD edge keeping macOS menu bar & apps usable on phones |
| `macos/Sources/JustRemoteCore/VirtualDisplayManager.swift` | `VirtualDisplayManager.virtualDisplayVendorID` | `0x4A52` | `verified` | ASCII "JR" (0x4A52) vendor ID uniquely identifying JustRemote virtual displays |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `CoreAudioVirtualMicBackend.startSinkOutput.asbd` | `32` | `verified` | CoreAudio Float32 PCM sink ASBD mBitsPerChannel = 32 |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `CoreAudioVirtualMicBackend.startSinkOutput.asbd` | `4` | `verified` | CoreAudio mono Float32 PCM frame size = 4 bytes (mBytesPerFrame/Packet) |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `CoreAudioVirtualMicBackend.startSinkOutput.asbd` | `48000.0` | `verified` | 48 kHz CoreAudio HAL virtual mic sink sample rate matching iOS capture |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.AudioRingBuffer.enqueuePCMS16LE.f` | `32768.0` | `verified` | Signed 16-bit PCM normalization divisor (2^15=32768.0) to Float32 [-1,1] |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.AudioRingBuffer.enqueuePCMS16LE.s16` | `8` | `verified` | 8-bit shift assembling little-endian Int16 PCM sample from 2 bytes |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.maxQueuedFrames` | `14400` | `verified` | 14,400 frames = 300 ms max mic jitter buffer at 48 kHz before catchup trim |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.primingFrames` | `5760` | `verified` | 5,760 frames = 120 ms initial mic ring prefill at 48 kHz avoiding underrun |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.ringCapacity` | `32768` | `verified` | Power-of-2 ring capacity (2^15=32768, ~683 ms at 48 kHz) for bitmask wrap |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.sampleRate` | `48000` | `verified` | 48 kHz mono virtual microphone PCM sample rate matching HAL driver |
| `macos/Sources/JustRemoteCore/VirtualMicBridge.swift` | `VirtualMicBridge.targetCatchupFrames` | `7200` | `verified` | 7,200 frames = 150 ms catch-up target buffer depth at 48 kHz on overflow |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketClientSession` | `8` | `verified` | Control queue depth >=8 flags isOutboundQueueSaturated (& 8-char queue ID) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketClientSession.close` | `250` | `verified` | 250 ms fallback timer cancelling TCP socket if Close frame send stalls |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketClientSession.close.alreadyClosed` | `1001` | `verified` | RFC 6455 1001 Going Away treated alongside 1000 as clean close |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketClientSession.enqueueReliable.immediate` | `64` | `verified` | Bounds WebSocket pending control queue at 64 frames under backpressure |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketClientSession.handlePong` | `0.1` | `verified` | 0.1 ms lower clamp on measured WebSocket Ping/Pong RTT telemetry |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode` | `0x8` | `verified` | RFC 6455 5.2 control frame boundary (opcode >= 0x8 denotes control frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.binary` | `0x2` | `verified` | RFC 6455 5.2 opcode 0x2 (binary data frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.close` | `0x8` | `verified` | RFC 6455 5.2 opcode 0x8 (connection close control frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.continuation` | `0x0` | `verified` | RFC 6455 5.2 opcode 0x0 (fragment continuation frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.ping` | `0x9` | `verified` | RFC 6455 5.2 opcode 0x9 (ping control frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.pong` | `0xA` | `verified` | RFC 6455 5.2 opcode 0xA (pong control frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.Opcode.text` | `0x1` | `verified` | RFC 6455 5.2 opcode 0x1 (UTF-8 text data frame) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `0x70` | `verified` | RFC 6455 5.2 RSV1-RSV3 bitmask (0x70) rejecting non-zero reserved bits |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `125` | `verified` | RFC 6455 5.5 max control frame payload length (125 bytes) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `126` | `verified` | RFC 6455 5.2 extended 16-bit payload length marker (126) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `127` | `verified` | RFC 6455 5.2 extended 64-bit payload length marker (127) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `3` | `verified` | RFC 6455 5.3 4-byte masking key index wrap (i & 3) & byte 3 offset |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `4` | `verified` | RFC 6455 5.3 4-byte client-to-server frame masking key length |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `63` | `verified` | RFC 6455 5.2 bit 63 (MSB) of 64-bit payload length must be zero |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode` | `8` | `verified` | RFC 6455 5.2 8-byte 64-bit extended payload length & 8-bit BE shift |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode.fin` | `0x80` | `verified` | RFC 6455 5.2 byte 0 FIN bit mask (0x80) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode.masked` | `0x80` | `verified` | RFC 6455 5.2 byte 1 MASK bit mask (0x80) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode.payloadLen` | `0x7F` | `verified` | RFC 6455 5.2 byte 1 7-bit payload length mask (0x7F) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.decode.rawOpcode` | `0x0F` | `verified` | RFC 6455 5.2 byte 0 4-bit opcode mask (0x0F) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encode` | `3` | `verified` | RFC 6455 5.3 4-byte masking key cyclic XOR index (i & 3) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encode.useMask` | `4` | `verified` | RFC 6455 5.3 validates 4-byte masking key length before applying mask |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `0x00` | `verified` | RFC 6455 5.2 cleared FIN bit (0x00) for non-final fragmented frames |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `0x0F` | `verified` | RFC 6455 5.2 4-bit opcode mask (0x0F) in header byte 0 |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `0x80` | `verified` | RFC 6455 5.2 FIN bit (0x80) in header byte 0 |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `10` | `verified` | RFC 6455 5.2 max unmasked header size (2B base + 8B 64-bit length) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `126` | `verified` | RFC 6455 5.2 threshold/marker 126 selecting 16-bit extended length |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader` | `127` | `verified` | RFC 6455 5.2 marker 127 selecting 64-bit extended payload length |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader.maskBit` | `0x00` | `verified` | RFC 6455 5.1 unmasked server-to-client MASK bit = 0x00 |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.encodeHeader.maskBit` | `0x80` | `verified` | RFC 6455 5.2 masked frame MASK bit = 0x80 |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketCodec.maxPayloadBytes` | `32` | `verified` | 32 MiB (32*1024*1024) max WebSocket frame payload limit against OOM DoS |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.handleAuthResponse` | `4001` | `verified` | App close code 4001 (RFC 6455 private range) for invalid/failed E2EE auth |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.handleAuthResponse` | `4029` | `verified` | App close code 4029 (mirrors HTTP 429) when per-IP auth rate limit trips |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.maxPreAuthFrameBytes` | `65536` | `verified` | 64 KiB cap on unauthenticated WebSocket frames against pre-auth DoS |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.processBuffer` | `1002` | `verified` | RFC 6455 7.4.1 1002 Protocol Error (plaintext post-auth or bad E2EE/UTF-8) |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.receiveNext` | `1009` | `verified` | RFC 6455 7.4.1 1009 Message Too Big when receive buffer exceeds cap |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.receiveNext` | `65536` | `verified` | 64 KiB NWConnection.receive read chunk size for WebSocket frame stream |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.receiveNext.maxBuf` | `64` | `verified` | 64-byte framing slack above payload cap covering RFC 6455 14B max header |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketFrameReader.start` | `4008` | `verified` | App close code 4008 (mirrors HTTP 408) when E2EE authResponse times out |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.Configuration` | `0.05` | `verified` | 50 ms minimum clamp on pingIntervalSeconds preventing timer spin |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.Configuration` | `0.15` | `verified` | 150 ms minimum clamp on idleTimeoutSeconds preventing instant disconnect |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.Configuration` | `0.25` | `verified` | 250 ms minimum clamp on authTimeoutSeconds for fast test/prod handshakes |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.activate` | `1001` | `verified` | RFC 6455 7.4.1 1001 Going Away when server stops during session activation |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.activate` | `1008` | `verified` | RFC 6455 7.4.1 1008 Policy Violation when replaced by another device |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.disconnectAllClients` | `4001` | `verified` | App close code 4001 disconnecting active client after token regeneration |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.disconnectClient` | `1008` | `verified` | RFC 6455 7.4.1 1008 Policy Violation for explicit host-initiated kick |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.handleNewConnection` | `5` | `verified` | 5s HTTP upgrade header read timeout defending against Slowloris attacks |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.readHTTPRequest` | `0x0A` | `verified` | ASCII LF (0x0A) in RFC 9112 HTTP/1.1 header terminator CRLFCRLF |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.readHTTPRequest` | `0x0D` | `verified` | ASCII CR (0x0D) in RFC 9112 HTTP/1.1 header terminator CRLFCRLF |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.readHTTPRequest` | `16384` | `verified` | 16 KiB NWConnection.receive read chunk for HTTP/1.1 request headers |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.readHTTPRequest` | `65536` | `verified` | 64 KiB max HTTP request header size before returning HTTP 431 |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.start` | `15` | `verified` | TCP keepaliveIdle=15s probing stale/half-open connections promptly |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.startPingTimer.checkInterval` | `0.05` | `verified` | 50 ms minimum ping-check timer interval preventing busy polling |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.startPingTimer.checkInterval` | `4.0` | `verified` | 4.0s max ping-check timer interval for prompt idle/ping detection |
| `macos/Sources/JustRemoteCore/WebSocketServer.swift` | `WebSocketServer.stop` | `1001` | `verified` | RFC 6455 7.4.1 1001 Going Away sent to active session on server stop |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.aspectRatioOverflowFactor` | `1.012` | `verified` | 1.2% aspect-ratio overflow slack before classifying window as too wide |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.fallbackMenuBarHeight` | `30.0` | `verified` | 30pt fallback macOS menu bar height when NSScreen.visibleFrame is unavailable |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.frameSettleTolerance` | `6.0` | `verified` | 6pt geometry tolerance absorbing macOS AX/AppKit rounding & chrome jitter |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.locateAXWindow` | `120.0` | `verified` | 120pt max L1 frame delta (x+y+w+h) accepting heuristic AXWindow match |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.locateAXWindow.geomDelta` | `5000.0` | `verified` | 5000pt sentinel penalty (>>120pt limit) when AX candidate frame is unreadable |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.locateAXWindow.titlePenalty` | `6.0` | `verified` | 6pt heuristic tie-breaker penalty when AX window title mismatches CGWindow |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.minSupportedAspectRatio` | `0.25` | `verified` | 0.25 (1:4) min aspect ratio floor preventing division/height explosion |
| `macos/Sources/JustRemoteCore/WindowFocusManager.swift` | `WindowFocusManager.minWindowDimension` | `360.0` | `verified` | 360pt minimum window width/height preventing unusable collapsed macOS windows |
