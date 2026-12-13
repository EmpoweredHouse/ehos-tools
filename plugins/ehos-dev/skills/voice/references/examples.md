# Before and after

Two rewrites by the rules of `ehos-dev:voice`.

The start of the promotions page of eh-os:

> **Before:** "A version reaches production by **promotion** (D-105). A candidate is a deployment
> that is active in an ephemeral environment of its application, where people can try it. […] The
> approval decides production's deployment, from the candidate's image and manifest, against
> production's own names, bindings and secrets (FM-23, FM-26, FM-27)."
>
> **After:**
>
> A promotion moves one version of an application to production. The
> [glossary of eh-os](https://github.com/EmpoweredHouse/eh-os/blob/main/docs/architecture/glossary.md)
> defines the words of this page.
>
> 1. Deploy the version to an ephemeral environment. An ephemeral environment is a temporary copy
>    of the application where people can try the version. This deployment is the *candidate*.
> 2. Ask for a promotion of the candidate to one production environment.
> 3. The process owner of the application approves or refuses the promotion.
>
> If the process owner approves, EHOS deploys the image and the manifest of the candidate to
> production. EHOS does not copy the names, the authority or the secrets of the ephemeral
> environment: it checks and resolves them again for production.

The source also says "bindings", alone. The glossary never shows that word alone, and the source
does not say which kind it means. Do not guess: ask the owner of the page, as rule 10 of "What to
say" tells you.

The start of the contract guide of `ehos_contract`:

> **Before:** "A business process is written down twice. First as a **domain**: the words its people
> use, the contexts it is split into, who acts in it and which systems it depends on. Then, once per
> process, as a **contract** […]"
>
> **After:**
>
> You describe a business in up to three kinds of Elixir module. The
> [glossary](https://github.com/EmpoweredHouse/ehos_contract/blob/main/packages/ehos_contract/docs/glossary.md)
> defines each word in italics.
>
> - A *domain* contains the words of the business, its contexts, its actors and the external systems
>   that it uses.
> - A *contract* belongs to one context. It contains the units that decide, their commands and
>   events, the reactions to the events, and the queries.
> - A *process module* describes one kind of run of the business, across one or more contracts,
>   and the promises of that run. A business with no run, such as a register of rooms, needs none.
>
> The engine reads these modules. At compile time, it refuses a model that contradicts itself. At
> run time, it records the events and compares them with the promises of each process.

The "before" text describes one contract for each process, with its promises. The rest of that
page says that a process module holds the promises. A rewrite is a good moment to find such a
contradiction: check the model against the code before you write the new text.
