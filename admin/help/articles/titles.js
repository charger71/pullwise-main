// Help article: see admin/help/topics.js. Markdown, as admin/help/markdown.js reads it.
export default String.raw`
**Titles** lists every comic, book and product your shop can sell. You don't type them in: the catalog fills itself.

![Titles → All](titles-all)

## Where Titles Come From

New titles arrive every hour from the Pullwise catalog, which brings in the Lunar and Penguin Random House lists for every shop. Incentive and ratio covers are never added. For anything the catalog doesn't carry, an owner can import a sheet on [Import](#help/import), or you can add a title by hand.

Your own changes (shop price, status, category, staff pick, hidden) are never overwritten by the catalog, with one exception: when the catalog marks a title **Canceled**, it becomes Canceled in your shop too.

**New This Wednesday** only ever means this week. If a title's release date moves later (the distributor delays it, or you change the date), it goes back to **Pre-Order**, or **Coming Soon** if its order cutoff has passed. Customers who reserved a title whose date moves later see it marked **Delayed** in their next weekly email.

## One Title, Several Distributors

A book that more than one distributor carries is one title, with each distributor's code, price and dates. Orders for it go to one of them:

- With distributor choices turned on (**Shop Settings → Distributors**), it's the publisher's choice (yours, or the default shown in Publisher Choices, such as DC from Lunar), else the first distributor on your list that carries it. A title with copies already on order stays with its distributor. If you don't order from any distributor that carries it, customers see it as Ask in store (or not at all) and its reservations are on **Ordering → Can’t Order**.
- Otherwise it's the distributor the title came with.

A title that moves to another distributor takes that distributor's code, price, cutoff and release date (a title already out takes only the code), unless copies are already on order. The title's details list every distributor with its code, and mark the one orders go to with **Orders go here** (and, with distributor choices on, why).

## The Tabs

- **All Titles**: search and filter everything. Search finds a title by any distributor's code, not just the one orders go to: type the code as one word with at least one digit and 4 or more characters. The search at the top of the admin and the Re-order search do too.
- **FOC This Week**: titles whose order cutoff is this week. From Wednesday it becomes **FOC Next Week**.
- **Out This Week**: what releases this Wednesday.

![The FOC tab](titles-foc)

## Change a Title

Click a title to see everything about it. From there you can:

- change its **status** or **category**, or fix the **cover** or **price**;
- mark it **Canceled** (a status) when it won't come out after all. A red bar goes across its cover, and it leaves pre-orders and your distributor orders. Customers who reserved it keep it on their pull list, marked Canceled by the publisher, and hear about it once in the next weekly email and in an app notification (an hour or more later, so a mistake can be changed back). Change the status back and their copies come back too;
- mark it a **Staff Pick** (shown on your homepage);
- **Hide** it from the website. Regular staff can hide a title; only owners can delete one.
- see **Who Ordered** it, and **Add to a Pull List** for a customer who asks for it: find them by name, phone, email or #pickup code, choose the copies and press **Add**. A pre-order goes on their pull list as usual; a title that's already out goes on as a re-order (see [Re-order](#help/receiving)).

> **Tip:** a title's name anywhere in the admin is a link: click it to open the same details without leaving the screen.
`;
