# Shadow Hunter — Guild Chat stage

## Added
- Private one-to-one chat with accepted friends.
- Friend selector populated from accepted friendships.
- Message history (latest 200 messages).
- Send messages up to 2,000 characters.
- Realtime incoming/outgoing message refresh through Supabase Realtime.
- Chat access is governed by the existing `accountability_messages` RLS policies.

## Deploy
1. Replace the files in your project/repository with these files.
2. Keep `index.html`, `config.js` and `accountability_setup.sql` in the same root folder.
3. The Accountability SQL must already have been run.
4. Commit and push to GitHub; Vercel will deploy the update automatically.

## Notes
The guild chat described above is one-to-one. Live Pomodoro status and historical study time use the separate setup below.

## Friend study time and signed-in account
For an existing deployment, run `friend_study_activity.sql` once in the Supabase SQL Editor for the project named in `config.js`, then deploy the updated `index.html`. The SQL requires the existing `player_saves` and Accountability tables. It can be rerun. It copies completed sessions from existing cloud saves into the friend activity table and keeps them in sync on subsequent saves. Friends can read shared session details only after they are connected.

To check the change, open the profile avatar and verify your signed-in email. In **Accountability → Friends' study sessions**, select an accepted friend and refresh after they save a session. The totals use your local calendar day, Monday-start week and calendar month. Sessions saved only on an offline device appear after they reach that account's cloud save.

For the live timer, open **Accountability → Side-by-side study session** and select the friend. Their Pomodoro appears after they start it while signed in with **Share my live study status with friends** enabled. They can turn that setting off in their profile while continuing to share completed study totals.
