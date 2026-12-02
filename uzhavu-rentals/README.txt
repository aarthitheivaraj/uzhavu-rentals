UZHAVU RENTALS - REAL VERSION (login + database + private ID proofs)
=====================================================================

What changed from the demo version
- Real login (passwords are stored safely by Supabase, never in the browser).
- One shared database: every farmer, vendor and admin sees the same data on any device.
- Vendor ID proofs are stored in a PRIVATE folder. Only that vendor and the admin can open them.
- All sample data and demo accounts are removed. The site starts EMPTY.
  Only data entered by real farmers and vendors is shown.
- The server (not the browser) fixes the price from the model year, blocks double booking,
  and decides who may see or change what. Even a person who edits the page code cannot cheat.
- Admin cannot be created from the website. It is created only by you in the Supabase dashboard.

FILES
  index.html     the website
  config.js      where you paste your Supabase URL and key (step 3)
  setup.sql      creates all tables, security rules and private storage (step 2)
  make_admin.sql makes your admin account (step 5)
  firebase.json  tells Firebase not to publish the README and SQL files

STEP 1  Create the free database  (about 5 minutes)
  1. Go to supabase.com and sign in (GitHub or Google). It is free, no card needed.
  2. Click New project. Name: uzhavu-rentals. Choose a database password (save it).
     Region: choose "South Asia (Mumbai)" if it is listed. Click Create.
  3. Wait until the project is ready.

STEP 2  Create the tables and security rules
  1. In Supabase left menu click "SQL Editor" -> "New query".
  2. Open setup.sql from this folder, copy ALL of it, paste, click Run.
     It should say "Success". You can safely run it again if needed.

STEP 3  Connect the website
  1. Supabase: Project Settings -> API (or "API Keys").
  2. Copy "Project URL" (looks like https://abcdxyz.supabase.co).
  3. Copy the "anon" "public" key. It is a very long text that starts with eyJ...
     (If you only see "publishable" keys, open the "Legacy API keys" tab and copy "anon".)
     This key is meant to be public. The security rules in setup.sql protect the data.
     NEVER paste the "service_role" key anywhere.
  4. Open config.js in Notepad and paste both values between the quotes. Save.

STEP 4  Turn OFF e-mail confirmation (needed for mobile-number login)
  Supabase: Authentication -> Sign In / Providers (or "Providers") -> Email
  -> turn OFF "Confirm email". Save.
  (Farmers log in with a 10-digit mobile number. Behind the scenes it becomes
   9876543210@phone.uzhavu.app, which is why e-mail confirmation must be off.)
  If you see a "Minimum password length" setting, set it to 8.

STEP 5  Create the admin account
  1. Supabase: Authentication -> Users -> Add user -> Create new user.
     Enter your admin e-mail and a strong password, tick "Auto Confirm User", Create.
  2. SQL Editor -> New query: open make_admin.sql, put your admin e-mail in it, Run.
  3. Log in on the website: Admin tab, with that e-mail and password.

STEP 6  Test on your own computer
  Open index.html in Chrome. Register a farmer and a vendor, upload the vendor's proof,
  log in as admin and approve it, list equipment, then book it as a farmer.

STEP 7  Publish (Firebase)
  In PowerShell, inside this folder:
      firebase deploy
  Your link stays https://uzhavu-rentals.web.app

IMPORTANT NOTES
- Free Supabase projects PAUSE after about 7 days with no use. Open the Supabase dashboard
  and click Restore before a demo or review. For real farmers use a paid plan later.
- Payment is still SIMULATED. For real money add a payment gateway (for example Razorpay).
  Until then, take payment in cash and use the app only to record bookings.
- Distances are straight-line estimates x1.3, not real road distance.
- Ask vendors for a photo of an ownership proof or a simple ID. Do not collect a full
  Aadhaar number. Tell users in a privacy note how long you keep proofs.
- If something does not work, press F12 in Chrome, open "Console", and send me the red error.
