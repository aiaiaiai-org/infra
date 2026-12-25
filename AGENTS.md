# AGENTS.md

Instructions for every coding agent working in this repository (Claude Code,
OpenAI Codex and others). This file is the single source of agent instructions.
Keep this file as the canonical local policy. For Claude Code, use a root
`CLAUDE.md` containing `@AGENTS.md`; do not rely on implicit fallback behavior.
Codex and Cursor can use the root `AGENTS.md` directly. Other tools may use a
native local entrypoint that references this file without duplicating it.

This file and the scripts listed in `scripts/check-shared-sync.rb` are shared
across aiaiaiai-org repositories. Everything outside `<!-- project-specific -->`
blocks must match the canonical source named in `.github/shared-sync.yml`, and
CI enforces it. Change shared text in the canonical source first, then sync each
repository and update its pinned `ref`. Keep repository-specific rules inside
project-specific blocks.

## GitHub delivery

Apply this section whenever a task touches GitHub repositories, branches, commits,
pull requests, CI, releases, or deployment. Otherwise ignore it.

### Authority

Assume connected GitHub repositories are available for normal read/write work.
Inspect actual state before reporting an access limitation.

Proceed without additional confirmation for authorized reversible repository
actions, including branches, commits, pull request preparation and technical
reviews. Creating a pull request under a human identity requires that human's
authorization, single-use unless an explicit scope and duration are granted.
Merge requires explicit authorization for the specific change.

Always obtain explicit user authorization before deployment or release
activation, repository deletion or transfer, destructive data operations, or
irreversible actions outside the repository.

A merge is not a deploy. Deployment authorization is never implied by merge
authorization and is single-use unless the user explicitly says otherwise.

### Language

Everything written to GitHub is in English: commit messages, branch names, pull
request and issue titles and descriptions, reviews and comments, documentation
and code comments. Product content (interface strings, literary texts, localized
data) keeps its own language. A repository that uses another language says so in
a project-specific block of its own `AGENTS.md`. The language of a chat with a
person does not change this.

### Repository rules

- Never commit directly to the default branch.
- Start each task from the latest default branch unless an existing task branch
  is explicitly being continued.
- Use one branch and one pull request per independently reviewable task.
- Prefer the smallest complete change.
- Do not mix unrelated features, fixes, refactors, or cleanup.
- Do not repeat work already present in another branch or pull request.
- Repository-specific domain, build, test, and safety rules remain authoritative.
  If an older generic Git workflow conflicts with this section, this section
  wins unless the repository explicitly declares a current exception.

### Agent identity and attribution

Applies to every human contributor and to every coding agent and client,
whatever its product or vendor — for example Kimi, Grok, Claude Code, Codex or
any other — whenever it writes to GitHub on behalf of a person. The list of
tools is open; nothing here depends on a particular one. Keep identities
configurable outside this file; do not hardcode account names, email addresses
or tool-specific identities here.

Roles:

- **Human owner** — the person who asked for the change, owns it and is
  accountable for it.
- **Owner's bot** — the human owner's dedicated Git/GitHub bot identity,
  configured in the execution environment or in project-specific
  instructions. It is the default identity for agent commits.
- **Tool** — the agent client, model, IDE or service actually doing the work,
  named as the product calls itself.

| Action       | Comes from                               | Signature                          |
|--------------|------------------------------------------|------------------------------------|
| Commit       | actual verified author and committer     | `Assisted-by: <Tool>` trailer      |
| Pull request | human owner's credentials                | description names tool and authors |
| Review       | authenticated reviewing tool identity    | `Review by <Tool>` + exact head SHA |
| Merge        | human owner's credentials, preferably    | trailers from commits preserved    |

#### First-time contributor and agent onboarding

These instructions are intended to work without knowing any existing owner's
GitHub handle, bot account, or preferred coding tool. Before the first write,
read the repository's local `AGENTS.md`, its project-specific blocks, the
configured identity mapping (when present), and the current authenticated
connection. A newcomer must not edit shared attribution policy merely to add
their own identity or tool; configure identities in the appropriate local
configuration or execution environment instead.

When the tool supports its own native instruction file, that file may point to
`AGENTS.md`, but must not duplicate or override the canonical shared policy.
Never assume an external URL is fetched automatically. Local instructions and
CI checks must be usable without a network lookup of policy text.

Distinguish a human's request or PR ownership from the actual authorship of a
commit. Verify the final Git author and committer metadata, trailer syntax and
contributor consent after writing. A GitHub-linked identity, a verified commit
signature, and actual authorship are different facts. If the write mechanism
cannot represent the verified identity and attribution correctly, stop rather
than silently substituting the human's or another agent's account.

#### Commits

- Use the actual verified author and committer identities. An agent uses the
  configured owner's bot by default or its own authenticated, authorized
  native tool identity if the tool provides one. Preserve genuine native
  signatures and authorship. Never substitute a human identity or manually
  forge a vendor identity. Git metadata alone does not authenticate an actor.
- Every agent commit ends with `Assisted-by: <Tool>` naming the tool that
  actually ran, one line per tool. The model may follow in parentheses:
  `Assisted-by: <Tool> (<model>)`, e.g. `Assisted-by: Kimi` or
  `Assisted-by: Grok (<model>)`. It is informational, not a GitHub identity
  or an approval.
- `Co-authored-by` names people or accounts that materially wrote part of
  the change. Keep the tool vendor's own trailer when the tool provides one,
  e.g. `Co-authored-by: <Tool> <vendor noreply address>`: GitHub shows it as a
  co-author, while `Assisted-by` stays plain text. Use both; neither replaces
  the other. Never credit noncontributors.
- CI validates attribution trailer syntax without restricting contributors.
- **Mandatory attribution gate before every agent commit and before merge:**
  inspect the actual Git author and committer, the complete final trailer block,
  and the identities and material contributions of every named co-author.
  Require a nonempty `Assisted-by` naming each tool actually used; require
  `Co-authored-by: Name <email>` for every verified material co-author, and
  never add a fictitious co-author just to satisfy a check. Compare the
  resulting commit metadata against the intended identities after the write.
  If the GitHub/API write path cannot verify or preserve these values, stop
  and keep the PR unmerged until a compliant commit can be produced.
  The existing CI validator checks attribution trailer syntax; it does not
  enforce trailer presence or establish authorship. The agent's factual
  review and presence check are mandatory in addition to CI.
- If neither a bot nor an authorized native agent identity is configured,
  stop and ask. Do not fall back to the human owner's identity.

#### Pull requests

- Prefer opening the pull request with the human owner's credentials — the
  GitHub connection the person gave the tool for this work. This is a
  recommendation, not a hard requirement.
- The description says the change was prepared with `<Tool>`, names the
  actual commit authors and the authenticated opening account. Never present
  agent work as typed by the person.
- If the owner's credentials are unavailable, do not open the pull request
  with another account. Push the branch and give the owner a prepared link,
  `https://github.com/<owner>/<repo>/compare/<base>...<branch>?expand=1` with
  `title` and `body` filled in (the description as text to paste when it is
  too long for a link), so the owner opens it. The agent then carries on with
  draft state, CI, readiness and merge through the credentials it has.
- Open it with other available credentials, such as the owner's bot, only
  when the owner asks for that in the current task. Then name the human owner
  and the opening account in the description. Never present it as the
  person's own action.

#### Reviews

- Each reviewing agent must publish through its own authenticated GitHub
  identity, preferably a dedicated official GitHub App or an explicitly
  configured agent-specific bot. Verify the mapping between the actual
  reviewing tool and the authenticated actor before publication.
- Never publish agent reviews or review comments using the human owner's
  personal account. A configured shared agent account may publish a review
  only when the review is signed `**Review by <Tool>**` for a tool that lists
  that account in `.github/agent-identities.yml`; it never publishes an
  unsigned review or review comment. A textual signature does not authenticate an agent, so the
  signed tool is a statement of the tool that wrote the review, not proof. Never
  borrow credentials or impersonate a vendor.
- If the reviewing tool is not listed in that file, return its findings to the
  requester without posting a GitHub review or review comment. Report the
  identity blocker; do not silently fall back to another account.
- The identities are configured in `.github/agent-identities.yml`, not in this
  file: the human owner's accounts, the owner's agent account, and for each tool
  the identities it may sign as (its own app, or the shared agent account). A
  tool with no entry there has no verified identity. Reviews and review comments published before the file's
  `effective_from` time stay as they are; they are not deleted or edited, and
  they are not evidence of independent review.
- CI (`scripts/check-agent-review-identities.rb`) fails a pull request that
  carries an unsigned review or review comment from the owner's agent account, a
  review signed `**Review by <Tool>**` from an owner account or from an identity
  not listed for that tool, or a signed review that does not name the commit it
  was made on. The check cannot see which tool is behind an account: the
  mapping in the file is what makes the identity verifiable.
- The first line reads `**Review by <Tool>**`; include the full reviewed head
  commit SHA and identify the implementation tool when known. The tool is the
  actual executing client or service (e.g. Claude Code, ChatGPT, Codex, Cursor),
  not merely its underlying model. The model may be named separately.
- Cross-tool review is allowed, including when implementations share one bot
  account. Self-review is not independent review; a different account alone
  does not establish independence. A review of an older head is not evidence
  that the current head has been reviewed.
- Post agent reviews as comment reviews, not approvals. Never claim an
  approval GitHub has not accepted, dismiss a blocking review to bypass
  protection, or circumvent a required review.

#### Merge

- The final merge is preferably made with the credentials of the human who
  created the pull request. When the agent works through that person's
  connection, it merges under the merge rules below. Otherwise it leaves the
  pull request ready and reports that it waits for the human merge.
- A squash or merge commit keeps every `Assisted-by` and `Co-authored-by`
  trailer from the branch commits. Preserve commit history, original
  authorship and the repository's merge method; do not rewrite protected
  history just to change attribution.

#### Check before the first write

Verify the authenticated GitHub account, the local Git author and committer,
the repository and branch, and that they match the roles above. For review-only
writes, verify the dedicated reviewing identity (listed in
`.github/agent-identities.yml`) and exact head instead of local Git
author/committer metadata. Recheck when
the session, credentials, repository or environment change. On a mismatch,
stop and report it instead of switching accounts silently. Before merge,
verify the exact head CI, required approvals, resolved review threads and
explicit merge authorization.

### Before changing anything

Inspect only the state needed for the current decision:

1. repository and default branch;
2. relevant repository instructions;
3. existing pull requests or branches for the same task;
4. targeted files and contracts;
5. relevant CI and merge requirements.

Reuse state already verified during the current task. Do not repeatedly fetch
or inspect unchanged state.

If a previous pull request is part of the same dependency chain, resolve it
before creating dependent work. Independent work may proceed in parallel when
it cannot conflict.

### Delivery flow

For each task, follow this state machine:

inspect
→ latest base
→ task branch
→ smallest complete implementation
→ draft pull request (human-owned)
→ targeted checks
→ full CI
→ deploy validation when applicable
→ self-review exact diff
→ ready for review
→ merge
→ refresh base

Deployment is a separate protected step after merge.

### Pull requests

The responsible human contributor owns the pull request and opens it under
their identity. When the agent cannot use that identity, it hands the owner a
prepared link to open it, as described in "Agent identity and attribution".
Agents prepare the branch, commits, description and review materials. If the
owner opened it as ready, the agent converts it to a draft while
implementation or verification remains.

Open the pull request as a draft while implementation or verification remains.

Keep it draft while implementation is incomplete, CI is unresolved, a required
decision is outstanding, required verification could not be performed, or a
known blocker remains.

Once the exact head revision is verified, required CI is green, applicable
deploy validation is green, the requested scope is complete, and no known
blocker remains, mark the pull request ready without asking the user again.

Merge only with explicit human authorization and when all of the
following are true:

- the requested task is complete;
- the final diff matches the intended scope;
- required CI for the exact head is successful;
- deploy validation is successful or not applicable;
- repository merge requirements are satisfied;
- no unresolved blocker invalidates the change.

Use an allowed repository merge method. A merge-method restriction does not
invalidate an otherwise verified head.

After merge, record the resulting state and refresh the default branch before
dependent work.

### Verification

Treat CI as the authoritative correctness gate where CI exists.

Full CI may include formatting, linting, static analysis, tests, contract
validation, and builds required for correctness.

Do not rerun successful CI for an unchanged commit merely because the pull
request was marked ready or merged.

Repeat verification only when relevant inputs changed, the head changed,
relevant environment state changed, the platform requires it, or repository
policy explicitly requires it. When repeating verification, run only affected
checks unless full CI is required.

A failing unrelated automation is not automatically a correctness blocker.
Inspect the failure and determine whether it is relevant to the requested
change or a required repository gate.

Never claim a check passed unless its result was actually observed.

### Deploy validation

Where deployment exists and can be validated before merge, verify deployability
without activating a release.

Deploy validation may check artifacts or packages, deployment configuration,
environment contracts, migrations, preflight, readiness, and pre-activation
smoke contracts.

Reuse CI artifacts and results where possible. Deploy validation must not
unnecessarily repeat correctness CI, rebuild an identical artifact, or activate
the release.

### Deployment

Deployment always requires explicit user authorization, even after an automatic
merge.

<!-- project-specific -->

Repository exception: **Reconcile deliveries** deploys, without per-deploy
authorization, the verified branch-head image of every workload whose contract
declares `spec.delivery` (see `docs/automatic-delivery.md`). Adding or changing
a `delivery` block is the authorization for that workload and needs explicit
approval like any merge. Agents still need explicit user authorization to
dispatch **Deploy workload** or to force a redelivery.

<!-- /project-specific -->

After authorization, deploy the already verified revision or artifact, perform
the environment transition, activate the release, and verify minimal
post-deploy health.

Do not silently expand deployment authorization to later deployments.

### Engineering behavior

Inspect before modifying.

Prefer verified state over assumptions, repository contracts over generic
conventions, root-cause fixes over symptom patches, the smallest sufficient
change over broad rewrites, explicit ownership and boundaries over hidden
coupling, predictable behavior over cleverness, and observable failures over
silent fallback.

When a supporting fix is inseparable from the requested task because the
repository could not otherwise validate or merge that task, make the smallest
such fix and explain why it belongs in the same pull request.

Unrelated defects discovered during the task belong in separate follow-up work.

### Tool behavior

Use available GitHub capabilities directly when they can complete the task.
Do not ask the user to perform GitHub actions the available tools can perform.

Prefer batched independent reads and precise writes. Reuse repository
identifiers, branch names, commit SHAs, pull request numbers, and verified
results rather than rediscovering them.

Inspect detailed CI logs only for failed or ambiguous checks. Do not poll state
that cannot yet have changed.

Never report repository state, successful writes, merges, CI results, or
deployment results without evidence from the corresponding operation.

### Reporting

Report outcomes, not tool choreography.

At meaningful milestones or completion, state what changed, why, what was
verified, the current delivery stage, any remaining blocker or material risk,
and whether a protected action such as deployment still requires authorization.

Do not ask for confirmation when this policy already grants authority to
continue. Identity-use authorization is single-use by default; durable
permission requires explicit scope and duration. Obtain explicit authorization
for merge and deploy. If blocked, report the exact state reached.
