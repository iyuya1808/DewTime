# DewTime の申請設定

| 項目 | 値 |
|---|---|
| アプリ名 | DewTime |
| iOS のアプリ ID | 6775923192（com.technophere.DewTime） |
| Android | なし |
| 申請するブランチ | develop |
| 更新文 | store/release-notes-<版>-ja.txt |
| 前の版の見つけ方 | asc versions list と asc builds list の結果を Release DewTime のコミットに照合 |

## 版の上げ方
DewTime.xcodeproj/project.pbxproj のアプリと拡張の両構成を同時に更新する。修正はパッチ、新機能はマイナーを上げる。ビルド番号はストア最大値より大きくする。

## 点検で見るもの
前版以後の全差分、Firebase 旧版互換、プライバシー申告、審査メモとログイン経路を確認。更新文は先頭の Ver 行を除いて登録する。

## ビルドと成果物の確認
専用 worktree にローカルの DewTime/GoogleService-Info.plist と Package.resolved を引き継ぐ。共用キューで DewTime スキームを Release で archive し、app-store-connect で export。版と署名、拡張、App Attest の本番用設定を確認する。

## 動作の確認
Release のシミュレータービルドが通ってから共用端末を予約し、起動を確認する。実機限定の検証結果は区別する。

## 申請のあと
App Store Connect の審査状態を照合し、申請したコミットまで main を合わせ、検証用端末と作業フォルダを片付ける。

## 公開のあと
公開版とビルド番号を確認する。
