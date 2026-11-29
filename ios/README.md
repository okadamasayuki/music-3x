# 倍速プレイヤー — iOS 版

Web 版(リポジトリ直下の `index.html`)と同じ「倍速再生 + 字幕同期」を、
SwiftUI + AVFoundation でネイティブアプリとして作り直したものです。

## Web 版との違い

ネイティブにしたことで、ブラウザではできなかったことができます。

| | Web 版 | iOS 版 |
| --- | --- | --- |
| 倍速 | ブラウザ依存(iOS Safari は不安定) | AVPlayer で 0.5x〜4.0x を安定再生 |
| 画面を消したら | 停止する | バックグラウンドで再生継続 |
| ロック画面 | 操作不可 | 再生 / 停止 / 10秒送り戻し / シーク |
| 音源 | 毎回ファイル選択 | 端末内に保存してライブラリ管理 |
| 続きから再生 | なし | 前回の停止位置を記憶 |
| 消音スイッチ | 影響を受ける | `.playback` カテゴリで鳴る |

## 必要なもの

- **Xcode**(App Store から入手。Command Line Tools だけでは開けません)
- iOS 16.0 以降の実機、またはシミュレータ
- 実機で動かす場合のみ Apple ID(無料。App Store 公開時のみ有料の Developer Program が必要)

## 開き方

```sh
cd ios
open Music3x.xcodeproj
```

実機に入れる場合は、Xcode で `Music3x` ターゲットの **Signing & Capabilities** を開き、
Team に自分の Apple ID を選んでください。`project.yml` の `DEVELOPMENT_TEAM` に
チーム ID を書いておけば、次回以降の生成で自動的に設定されます。

## プロジェクトの再生成

`.xcodeproj` は [XcodeGen](https://github.com/yonaskolb/XcodeGen) で `project.yml` から生成しています。
ソースファイルを追加・削除したら、次を実行すれば構成が更新されます。

```sh
cd ios
xcodegen generate
```

`Sources/` 配下は自動で拾われるので、通常 `project.yml` を触る必要はありません。

## 音源と字幕の入れ方

アプリ内の「＋」から「ファイル」アプリ経由で読み込むほか、
Finder で iPhone を繋いで **ファイル → Music3x** に直接ドラッグしても入ります
(`UIFileSharingEnabled` を有効にしてあります)。

直接置かれたファイルは、アプリを起動したときと前面に戻したときに自動で拾われ、
一覧に追加されます。`library.json` を手で書く必要はありません。

字幕は SRT / WebVTT に対応しています。音源と同じ名前の字幕ファイル
(例: `lesson01.mp3` と `lesson01.srt`)を入れておくと、取り込み時に自動で紐付きます。

## Mac 版(Mac mini 用のデスクトップアプリ)

同じ画面と再生の仕組みを、Mac のネイティブアプリとしても作れます(ターゲット `Music3xMac`)。
`Sources/` を iPhone 版と共有し、Mac にしかないものは `MacSources/` に置いています。

```sh
./mac/install_desktop_app.sh     # 作って /Applications/倍速プレイヤー.app に入れ、開く
```

Mac 版にだけあるもの:

- **iPhone から更新**(窓の右上のボタン、設定タブ、⌘R): iPhone の倍速プレイヤーにある音源・字幕・
  覚えた印・できた印・続きの位置を、そっくりこの Mac へ写します。正しいのはいつも iPhone 側で、
  Mac で付けた印は上書きされます。Xcode の `devicectl` で iPhone のアプリの書類フォルダを直接読むので、
  iPhone が同じ Wi-Fi にいれば iPhone のアプリを開いていなくても動きます(この Mac と組になっていること)。
  音源は大きさと日付が同じなら取り直さないので、2 回目からは数秒です。iPhone で消した音源はゴミ箱へ移します。
- **ほかのアプリの音で一時停止**(設定タブ、既定で入): Chrome の YouTube などが鳴り出したら止め、
  止んだら続きから再開します。自分で止めていたときは再開しません。鳴っている最中に自分で再生を押したら、
  その音が止むまで止めません。
  - Core Audio のプロセス一覧で「音を出す流れを回しているアプリ」を見つけ、そのアプリの音だけを
    Core Audio のタップで受けて、実際に音が出ているか(-60 dBFS 超え)を確かめます。
    0.03 秒ごとに見て、はっきりした音が 2 回続いたら止めます。Chrome は動画を止めると音を完全なゼロにするので、
    ゼロが 0.25 秒続いたら再開します(動画の中の静かな所はふつうゼロにならない)。ゼロではない小さな音のままなら 2 秒待ちます。
    実測で、止まるまで約 0.11 秒、再開まで約 0.37 秒(Chrome で鳴らす・止めるから数えて)。
    タップを回すのは、こちらが鳴っているか、ほかの音で止めている間だけです。
  - タップには「システムオーディオ録音」の許可が要ります(初めて要る場面で確認が出ます)。
    許可が無い間は流れの有無だけで決めるので、Chrome は止めても 10 秒ほど流れを回し続けるぶん、
    再開が遅れます(ページを開いただけで流れを回すこともあり、そのときは鳴る前に止まります)。
  - 通知音(systemsoundserverd)やシミュレータの音は数えません。
- キーボード: スペースで再生/一時停止、← → で前後の項目。文字を打っている間は横取りしません。

置き場所は `~/Library/Application Support/Music3x/Media`(設定タブの「Finder で開く」)。
改善メモ・声の印・使える期限の表示は iPhone 版だけのものなので、Mac 版には入れていません。

試験用(Debug)のビルドでは、`notifyutil -p music3x.mac.snapshot` で窓の中身を
`defaults read com.okadamasayuki.music3x.mac snapshotPath` の PNG に書き出せます
(画面に鍵がかかっていても確かめられる)。`music3x.mac.state` で様子を同じ場所の .txt に、
`music3x.mac.sync` で「iPhone から更新」を走らせます。iPhone 版の検証用の合図(TestSignals)も使えます。

## 構成

| ファイル | 役割 |
| --- | --- |
| `Sources/Music3xApp.swift` | エントリポイント |
| `Sources/Model/SubtitleCue.swift` | SRT / VTT パーサーと二分探索 |
| `Sources/Model/Track.swift` | 音源 1 件を表すモデル |
| `Sources/Model/LibraryStore.swift` | 端末内のファイル管理と永続化 |
| `Sources/Player/PlayerEngine.swift` | AVPlayer のラッパー。倍速・字幕同期・ロック画面 |
| `Sources/Views/` | SwiftUI の画面一式 |
| `project.yml` | XcodeGen のプロジェクト定義 |

## 実装上のポイント

- **音程の維持**: 4x でも声が高くなりません。オフにすると `.varispeed`
  (テープ早回し相当)に切り替わります。
- **音の伸ばし方**: 音程を保つ方式は聞こえ方がはっきり変わるため、画面から選べます。
  「話し声」は `.timeDomain` で子音の輪郭が残り、YouTube 等の倍速に近い聞こえ方。
  「音楽」は `.spectral` で音の質感を保ちますが、話し声では輪郭がぼやけがちです。
  方式を変えたときは同じ位置へシークし直します。既に読み込まれた音には
  設定変更が反映されないためです。
- **字幕の同期**: 0.1 秒ごとのタイムオブザーバで現在位置を見て、
  直前のキューが有効なら探索を省略、切り替わったときだけ二分探索します。
- **バックグラウンド再生**: `UIBackgroundModes: audio` と
  `AVAudioSession` の `.playback` カテゴリの両方が必要です。片方だけでは止まります。
