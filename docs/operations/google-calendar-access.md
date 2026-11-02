# Google Calendar access

How to get the Google Workspace approval that Delia's calendar features need, on Windows and on the Mac. No code reads a calendar yet; the calendar features can't connect until IT approves.

## Why IT has to approve it

- **Windows:** Delia reads Google Calendar through a Google OAuth client.
  - Delia ships no client. The company creates a "Desktop app" client in one of its Google Cloud projects, set to Internal (its own domain only), with the Google Calendar API turned on.
  - Each user enters that client's ID and secret in Delia, which keeps them in the OS credential store.
  - The only scope is `https://www.googleapis.com/auth/calendar.events.readonly`. Delia reads event titles, times, attendees and descriptions.
  - It reads them every 10 minutes while connected, and when a recording starts. It never writes to Google.
- **Mac:** Delia reads calendars through macOS, so the work Google account must be added in System Settings → Internet Accounts.
- **Admin controls on both:** Workspace admins can block unapproved apps (Admin console → Security → API controls), and can block adding the account to macOS.
- **Without the approval:** recordings still work. They are named after the meeting app instead of the event, and the home page shows no upcoming meetings.

## Request to send to IT

> Hi! I'd like to use a desktop note-taking app on my work laptop that names my call notes after the current meeting in my Google Calendar. It only reads my own calendar events (titles, times, attendees and descriptions, read-only) and doesn't send them anywhere else.
>
> For that I need two things in Google Workspace:
> 1. A Google OAuth client of type "Desktop app", set to Internal (our domain only), in one of our Google Cloud projects with the Google Calendar API turned on. It only needs the read-only scope `calendar.events.readonly`. Could you create it, or let me create one in a project I can use, and share the client ID and secret with me?
> 2. On my Mac, permission to add my work Google account in System Settings → Internet Accounts, so the built-in Calendar shows my work calendar.
>
> If unapproved apps are blocked under Security → API controls, the client would also need to be marked as trusted there. Happy to give more detail. Thanks!

## What the admin sets up

1. **Turn on the API:** in a Google Cloud project of the company's Workspace organization, enable the **Google Calendar API**.
2. **Consent screen:** user type **Internal**. External clients in testing mode lose their sign-in every 7 days, and External clients in production need Google's verification for this scope.
3. **Client:** Credentials → Create credentials → OAuth client ID, application type **Desktop app**. Hand the client ID and secret to the people who use Delia, not in a shared document.
4. **If API controls restrict third-party apps:** mark the client as trusted for the Google Calendar API.
5. **For the Mac:** allow Google accounts to be added to macOS (Internet Accounts) for the users who need Delia there.
