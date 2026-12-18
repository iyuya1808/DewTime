# アカウント削除（1.1.0〜・自動）

- アプリの削除申請は `requestAccountDeletion` が `accountDeletionRequests/{uid}` に pending で記録する。
- 毎日4時（日本時間）に `processAccountDeletions` が、申請から1時間以上たった申請を処理する（1時間待つのは、アプリが Sign in with Apple の取り消しを先に済ませるため）。
  1. processing にして新しい書込みを止め、処理中の書込みが終わるまで待つ。
  2. Firebase: トークン失効、`users/{uid}` 以下と `migrationUsers/{uid}` を削除、Auth ユーザーを削除。
  3. 旧 Supabase（ID が UUID の移行ユーザーだけ）: Auth 管理 API で削除し、`erase_legacy_user`（`supabase/migrations/202612180001_erase_legacy_user.sql`、service_role だけ実行可）で残りと監査記録を消す。
  4. 両方で何も残っていないことを確かめてから completed。受付番号と状態だけ残す（再取込の除外にも使う）。
- 失敗した申請は processing のまま翌日また試す。失敗するとメール通知「DewTime アカウント削除の失敗」が届く（Cloud Monitoring、dewtime-technophere）。
- Supabase の鍵は Secret Manager の `LEGACY_SUPABASE_ADMIN_KEY`（Supabase の secret キー）。旧 Supabase を止めるときは、この関数・鍵・`legacy-admin.js` も外す。
- 端末内のデータと Apple 側の購入履歴は対象外。
