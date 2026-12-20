# Security

## Reporting a problem

Please don't open a public issue for a security problem. Use **Report a vulnerability** on the **Security** tab of
this repository instead, which only the maintainer can see. You will get an answer within a few days.

## What can be reached from outside

Only phone access, and only while it is turned on in **Linger › iPhone…**. The rest of Linger talks to nothing but
the SSH and database connections you open yourself.

While phone access is on:

- Linger listens on this Mac only: `127.0.0.1`, port 47319.
- Linger runs its own Tailscale, in userspace mode and in its own folder
  (`~/Library/Application Support/Linger/Tailscale`), and has Tailscale's `serve` lead
  `https://<your-mac>.<your-tailnet>.ts.net` to that port. The address exists only inside your tailnet. Linger never
  uses Tailscale Funnel, so it is never on the public internet.
- When phone access is turned off, or Linger quits or crashes, the route is taken down and Linger's Tailscale stops.

## How a phone gets in

1. **Pairing.** A six-digit code shown on the Mac, good for ten minutes, for one phone, with five tries. The phone then
   gets a random key, of which the Mac keeps only a hash.
2. **Face ID.** The phone makes a passkey, and the Mac keeps its public half. Whenever the app is opened after more than
   five minutes away, the Mac has the passkey sign a fresh challenge. Without iCloud Keychain on the phone this step is
   skipped, and the key from pairing guards it alone.
3. **Only Linger's own page.** The Mac checks the address each request was sent to and the page it came from, so that
   a website open in a browser on the Mac can't talk to it. The page itself only loads what comes from the Mac.
4. **Removing.** **Remove** on the Mac's iPhone page ends a phone's access at once and closes its connection.

## Notifications

They go through Apple's push service, sealed so that Apple can't read them (RFC 8291) and signed with a key that only
this Mac has (RFC 8292). Linger sends them to Apple's push servers and nowhere else.

## What you should do

- In your tailnet's access rules, allow only port 443 to the Mac. In userspace mode, Tailscale passes any port of the
  Mac's Tailscale address on to the Mac itself. The README shows how, under *Keep the rest of the Mac closed*.
- Keep your tailnet to your own devices.
- Remove phones you no longer use.

## What Linger never does

- Open a port to the internet, or send anything through a server of its own.
- Read the clipboard for a program: programs may put text on it, but never read it.
- Send anything about you anywhere. There is no account and no tracking.
