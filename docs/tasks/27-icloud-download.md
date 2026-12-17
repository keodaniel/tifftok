# Task 27: iCloud originals download directly (2026-12-17)

DK, on TestFlight 1.0 (9): picking an iCloud-only video showed "Downloading from iCloud N%" far slower than Photos' own download of the same original (Photos downloads the full original when you edit a video).

## What the code did
- One request per pick, no duplicates: `UploadCoordinator.runNew` calls `VideoLoader.requestAsset` once and hands the same `AVAsset` to audio, face scan and mouth tracking. The picker only passes the asset id (no `loadTransferable`), and Home's thumbnails never use the network.
- That request was `PHImageManager.requestAVAsset` (`isNetworkAccessAllowed`, `.highQualityFormat`): Photos' request for a playable video. The percent is Photos' own download progress.
- Nothing kept the downloaded file, so the clip editor and exports asked iCloud again later.

## Change
- `VideoLoader.requestAsset` (Photos ids) now tries, in order:
  1. a copy this phone already downloaded (`Caches/icloud-originals`, named by asset id + modification date, so an edit in Photos never reuses an old copy);
  2. the full original if Photos holds it on the phone (`requestAVAsset` with the network off; a smaller Optimize Storage copy doesn't count);
  3. a direct download of the file with `PHAssetResourceManager.requestData` (the edited render if the video was edited, else the original), streamed to disk, with Photos' progress, cancellable, logging size, time and MB/s;
  4. the old `requestAVAsset` with network, for slow-motion videos and if the direct download fails.
- At most two downloaded originals are kept; older ones and unfinished `.part` files are deleted when a new download starts. iOS may also clear them when space runs low.
- Pure decisions (file name, what to prune, MB/s) are in `TiffTokCore/OriginalCache.swift` with tests.

## Check on the phone
- Pick an iCloud-only video in TiffTok and time "Downloading from iCloud" against opening the same kind of video in Photos' editor. Diagnostics shows "iCloud download: N MB in T (X MB/s)".
- Open that episode's clips afterwards: no download, and Diagnostics says "Using the original downloaded earlier".
