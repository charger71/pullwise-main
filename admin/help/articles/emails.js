// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
Pullwise emails customers for you. **Emails** is where you set when, check how they look, and see what was sent.

![Emails → Email Settings](emails-settings)

## The Emails

- **The weekly pull list email**: what's ready for pickup, what's coming this week, what's coming up and any reserved titles canceled by the publisher, with a link to change their list. A reserved title whose release date moved later is marked **Delayed**, with the date they were last told ("out Wed, Dec 23 (delayed from Wed, Dec 9)"), once, in the next email. Sent at the day and time you set.
- **"Your books are in"**: sent to customers whose newly arrived titles haven't been announced yet, within the sending hours you set.
- **Pickup reminder and pause emails**: only when pausing is on. Their words are set in **Shop Settings → Pickups & Accounts**.

Each customer can turn the weekly and arrival emails off on their account, and you can on their **Profile**.

## Check an Email Before It Goes Out

Open **Send**.

![Emails → Send](emails-send)

1. Click **Preview** to see the email as a customer will.
2. Click **Send a Test to Me** to get it in your own inbox.

![An email preview](emails-preview)

> **Tip:** never use **Send to Everyone Now** to test. It emails every opted-in customer.

Save any change on **Email Settings** first: previews and tests use the saved settings.

## Email Log

Every email sent, to whom and when. Use it when a customer says they didn't get one (and suggest they check spam).

![Emails → Email Log](emails-log)
`;
