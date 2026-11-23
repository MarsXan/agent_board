import Foundation

/// Built-in workflows and agents as earlier versions of AgentBoard wrote them into projects. A project file that
/// still matches one of these was never edited, so it can be replaced with the current version.
enum BuiltInHistory {
    /// As AgentBoard 0.6 wrote them.
    static let workflows: [(id: String, text: String)] = [
        ("feature", #"""
        # A spec, a build, four reviews in parallel, then an approver. Changes go back to the
        # builder at most twice; after that, or when the approver escalates, the run waits for you.
        id: feature
        name: Feature
        description: Spec writer, builder, security, UX, UI and code reviews in parallel, then an approver.
        for: [feature]
        start: spec
        nodes:
          spec: { kind: agent, role: spec-writer }
          build: { kind: agent, role: builder, session: resume }
          security: { kind: agent, role: security-reviewer }
          ux: { kind: agent, role: ux-reviewer }
          ui: { kind: agent, role: ui-reviewer, title: UI design }
          code: { kind: agent, role: code-reviewer }
          reviews: { kind: join, title: Wait for all reviews, wait: all }
          approver: { kind: agent, role: approver }
          merge: { kind: git, title: Merge to main, action: merge }
          needs-human: { kind: human, title: Needs you, ask: "The approver escalated, or the reviewers still want changes after two rounds. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - spec -> build
          - build -> security, ux, ui, code
          - security, ux, ui, code -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: build, when: any(changes), max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: reviews, to: approver, when: all(pass), label: all pass }
          - { from: approver, to: merge, when: approve, label: Approve }
          - { from: approver, to: needs-human, when: escalate, label: Escalate }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
        """#),

        ("bug", #"""
        # Triage, a failing test, a fix that loops on failing checks, two reviews, then an approver.
        id: bug
        name: Bug
        description: Triage, reproduce with a failing test, fix, checks, code and regression reviews, approver.
        for: [bug]
        start: triage
        nodes:
          triage: { kind: agent, role: triage }
          triage-gate: { kind: human, title: Needs info, ask: "Triage needs more information or doesn't think this is a bug. Approve to fix it anyway, send it back with the details, or reject it." }
          reproduce: { kind: agent, role: reproducer }
          fix: { kind: agent, role: fixer, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          regression: { kind: agent, role: regression-reviewer }
          reviews: { kind: join, title: Wait for both reviews, wait: all }
          approver: { kind: agent, role: approver }
          merge: { kind: git, title: Merge to main, action: merge }
          needs-human: { kind: human, title: Needs you, ask: "The fix needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - { from: triage, to: reproduce, when: confirmed }
          - { from: triage, to: triage-gate, when: needs-info|not-a-bug }
          - { from: triage-gate, to: reproduce, when: approved }
          - { from: triage-gate, to: triage, when: sent-back }
          - { from: triage-gate, to: stopped, when: rejected }
          - reproduce -> fix
          - fix -> checks
          - { from: checks, to: fix, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code, regression
          - code, regression -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: fix, when: any(changes), max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: reviews, to: approver, when: all(pass), label: all pass }
          - { from: approver, to: merge, when: approve, label: Approve }
          - { from: approver, to: needs-human, when: escalate, label: Escalate }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: fix, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
        """#),

        ("idea", #"""
        # From an idea to a running project: a PRD you approve, an architecture reviewed for security and
        # delivery that you approve, a backlog, a skeleton that passes its checks, then every backlog item
        # through its own workflow.
        id: idea
        name: Idea to project
        description: PRD, architecture with reviews, backlog, skeleton, then the backlog through the factory.
        for: [idea]
        start: prd
        nodes:
          prd: { kind: agent, role: product-strategist, title: Product requirements, session: resume }
          prd-gate: { kind: human, title: Approve the PRD, ask: "Read docs/prd.md. Approve it, or send it back with notes." }
          architecture: { kind: agent, role: architect, session: resume }
          security: { kind: agent, role: security-architect }
          delivery: { kind: agent, role: devops-reviewer }
          reviews: { kind: join, title: Wait for both reviews, wait: all }
          arch-gate: { kind: human, title: Approve the architecture, ask: "Read docs/architecture.md and the ADRs in docs/adr/. Approve, or send it back with notes." }
          plan: { kind: agent, role: planner, title: Milestones and backlog }
          scaffold:
            kind: agent
            role: builder
            title: Skeleton
            session: resume
            prompt: |
              Build the skeleton of every component in docs/architecture.md: the project layout, build files,
              configuration for each environment, one end-to-end path through the system (for example a health
              check from each client to the backend), test setup with one passing test per component, and CI.
              No product features yet; those come from the backlog.
          checks: { kind: check, title: "Tests, lint and build" }
          skeleton-gate: { kind: human, title: Approve the skeleton, ask: "The skeleton is ready. Approve to merge it and start building the backlog, or send it back." }
          merge: { kind: git, title: Merge to main, action: merge }
          factory: { kind: workflow, title: Build the backlog, workflow: children, parallel: 1 }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - prd -> prd-gate
          - { from: prd-gate, to: architecture, when: approved }
          - { from: prd-gate, to: prd, when: sent-back }
          - { from: prd-gate, to: stopped, when: rejected }
          - architecture -> security, delivery
          - security, delivery -> reviews
          - { from: reviews, to: architecture, when: any(changes), max: 2, exhausted: arch-gate, label: changes (max 2) }
          - { from: reviews, to: arch-gate, when: always }
          - { from: arch-gate, to: plan, when: approved }
          - { from: arch-gate, to: architecture, when: sent-back }
          - { from: arch-gate, to: stopped, when: rejected }
          - plan -> scaffold
          - scaffold -> checks
          - { from: checks, to: scaffold, when: fail, max: 2, exhausted: skeleton-gate, label: fails (max 2) }
          - { from: checks, to: skeleton-gate, when: pass }
          - { from: skeleton-gate, to: merge, when: approved }
          - { from: skeleton-gate, to: scaffold, when: sent-back }
          - { from: skeleton-gate, to: stopped, when: rejected }
          - merge -> factory
          - factory -> done
        """#),

        ("chore", #"""
        # Small, well-understood work: plan, build, checks, one code review.
        id: chore
        name: Chore
        description: Plan, build, checks and a code review, for refactors and maintenance.
        for: [chore]
        start: plan
        nodes:
          plan: { kind: agent, role: planner, title: Plan }
          build: { kind: agent, role: builder, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          merge: { kind: git, title: Merge to main, action: merge }
          needs-human: { kind: human, title: Needs you, ask: "This chore needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - plan -> build
          - build -> checks
          - { from: checks, to: build, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code
          - { from: code, to: build, when: changes, max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: code, to: needs-human, when: escalate }
          - { from: code, to: merge, when: pass }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
        """#),

        ("release", #"""
        # Version, changelog and release notes; full checks; you approve; merge and tag.
        id: release
        name: Release
        description: Release manager, full checks, your approval, then merge and tag.
        for: [release]
        start: prepare
        nodes:
          prepare: { kind: agent, role: release-manager, title: Version and changelog, session: resume }
          checks: { kind: check, title: Full checks }
          gate: { kind: human, title: Approve the release, ask: "The version, changelog and checks are ready. Approve to merge and tag the release." }
          merge: { kind: git, title: Merge to main, action: merge }
          tag: { kind: git, title: Tag the release, action: tag }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - prepare -> checks
          - { from: checks, to: prepare, when: fail, max: 2, exhausted: gate, label: fails (max 2) }
          - { from: checks, to: gate, when: pass }
          - { from: gate, to: merge, when: approved }
          - { from: gate, to: prepare, when: sent-back }
          - { from: gate, to: stopped, when: rejected }
          - merge -> tag
          - tag -> done
        """#),

        ("hotfix", #"""
        # The fast path for production: fix, checks, a security review, your approval, merge.
        id: hotfix
        name: Hotfix
        description: Fixer, checks, security review and your approval, for urgent production fixes.
        for: [hotfix]
        start: fix
        nodes:
          fix: { kind: agent, role: fixer, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          security: { kind: agent, role: security-reviewer }
          gate: { kind: human, title: Approve the hotfix, ask: "Approve to merge this hotfix, send it back with a note, or reject it." }
          merge: { kind: git, title: Merge to main, action: merge }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - fix -> checks
          - { from: checks, to: fix, when: fail, max: 2, exhausted: gate, label: fails (max 2) }
          - { from: checks, to: security, when: pass }
          - { from: security, to: fix, when: changes, max: 1, exhausted: gate, label: changes (max 1) }
          - { from: security, to: gate, when: pass|escalate }
          - { from: gate, to: merge, when: approved }
          - { from: gate, to: fix, when: sent-back }
          - { from: gate, to: stopped, when: rejected }
          - merge -> done
        """#),

        ("spike", #"""
        # Answer a question with evidence. Nothing is merged; the findings stay on the run's branch.
        id: spike
        name: Spike
        description: A researcher answers a technical question in a findings document.
        for: [spike]
        start: research
        nodes:
          research: { kind: agent, role: researcher, session: resume }
          review: { kind: human, title: Read the findings, ask: "Read the findings document on the run's branch. Approve to finish, or send it back with more questions." }
          done: { kind: end }
        edges:
          - research -> review
          - { from: review, to: research, when: sent-back }
          - { from: review, to: done, when: approved|rejected }
        """#),

        // As AgentBoard 0.7 wrote them.
        ("feature", #"""
        # A spec, a build, then the checks and four reviews in parallel, then an approver. Changes and failing
        # checks go back to the builder at most twice; after that, or when the approver escalates, the run waits
        # for you. The merge brings in the latest main first; conflicts go to the merge resolver.
        id: feature
        name: Feature
        description: Spec writer, builder, then checks with security, UX, UI and code reviews in parallel, then an approver.
        for: [feature]
        start: spec
        nodes:
          spec: { kind: agent, role: spec-writer }
          build: { kind: agent, role: builder, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          security: { kind: agent, role: security-reviewer }
          ux: { kind: agent, role: ux-reviewer }
          ui: { kind: agent, role: ui-reviewer, title: UI design }
          code: { kind: agent, role: code-reviewer }
          reviews: { kind: join, title: Wait for the checks and reviews, wait: all }
          approver: { kind: agent, role: approver }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "The approver escalated, or the change still has review findings or failing checks after two rounds, or it can't merge cleanly. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - spec -> build
          - build -> checks, security, ux, ui, code
          - checks, security, ux, ui, code -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: build, when: "any(changes|fail)", max: 2, exhausted: needs-human, label: changes or failing checks (max 2) }
          - { from: reviews, to: approver, when: all(pass), label: all pass }
          - { from: approver, to: merge, when: approve, label: Approve }
          - { from: approver, to: needs-human, when: escalate, label: Escalate }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: build, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
        """#),

        ("bug", #"""
        # Triage, a failing test, a fix that loops on failing checks, two reviews, then an approver.
        id: bug
        name: Bug
        description: Triage, reproduce with a failing test, fix, checks, code and regression reviews, approver.
        for: [bug]
        start: triage
        nodes:
          triage: { kind: agent, role: triage }
          triage-gate: { kind: human, title: Needs info, ask: "Triage needs more information or doesn't think this is a bug. Approve to fix it anyway, send it back with the details, or reject it." }
          reproduce: { kind: agent, role: reproducer }
          fix: { kind: agent, role: fixer, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          regression: { kind: agent, role: regression-reviewer }
          reviews: { kind: join, title: Wait for both reviews, wait: all }
          approver: { kind: agent, role: approver }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "The fix needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - { from: triage, to: reproduce, when: confirmed }
          - { from: triage, to: triage-gate, when: needs-info|not-a-bug }
          - { from: triage-gate, to: reproduce, when: approved }
          - { from: triage-gate, to: triage, when: sent-back }
          - { from: triage-gate, to: stopped, when: rejected }
          - reproduce -> fix
          - fix -> checks
          - { from: checks, to: fix, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code, regression
          - code, regression -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: fix, when: any(changes), max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: reviews, to: approver, when: all(pass), label: all pass }
          - { from: approver, to: merge, when: approve, label: Approve }
          - { from: approver, to: needs-human, when: escalate, label: Escalate }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: fix, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: fix, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
        """#),

        ("chore", #"""
        # Small, well-understood work: plan, build, checks, one code review.
        id: chore
        name: Chore
        description: Plan, build, checks and a code review, for refactors and maintenance.
        for: [chore]
        start: plan
        nodes:
          plan: { kind: agent, role: planner, title: Plan }
          build: { kind: agent, role: builder, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "This chore needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - plan -> build
          - build -> checks
          - { from: checks, to: build, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code
          - { from: code, to: build, when: changes, max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: code, to: needs-human, when: escalate }
          - { from: code, to: merge, when: pass }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: build, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
        """#),
        // As AgentBoard wrote it from item sizes until small bugs went straight to the fixer.
        ("bug", #"""
        # Triage, a failing test, a fix that loops on failing checks, two reviews, then an approver. A small bug
        # skips the regression review and the approver; a medium one skips the approver.
        id: bug
        name: Bug
        description: Triage, reproduce with a failing test, fix, checks, code and regression reviews, approver.
        for: [bug]
        start: triage
        nodes:
          triage: { kind: agent, role: triage }
          triage-gate: { kind: human, title: Needs info, ask: "Triage needs more information or doesn't think this is a bug. Approve to fix it anyway, send it back with the details, or reject it." }
          reproduce: { kind: agent, role: reproducer }
          fix: { kind: agent, role: fixer, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          regression: { kind: agent, role: regression-reviewer, sizes: [medium, large] }
          reviews: { kind: join, title: Wait for both reviews, wait: all }
          approver: { kind: agent, role: approver, sizes: [large] }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "The fix needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - { from: triage, to: reproduce, when: confirmed }
          - { from: triage, to: triage-gate, when: needs-info|not-a-bug }
          - { from: triage-gate, to: reproduce, when: approved }
          - { from: triage-gate, to: triage, when: sent-back }
          - { from: triage-gate, to: stopped, when: rejected }
          - reproduce -> fix
          - fix -> checks
          - { from: checks, to: fix, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code, regression
          - code, regression -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: fix, when: any(changes), max: 2, exhausted: needs-human, label: changes (max 2) }
          - { from: reviews, to: approver, when: all(pass), label: all pass }
          - { from: approver, to: merge, when: approve, label: Approve }
          - { from: approver, to: needs-human, when: escalate, label: Escalate }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: fix, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: fix, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
        """#),
        // As AgentBoard wrote it until its checks and code review ran side by side.
        ("quick", #"""
        # Small ideas and tools, built in one go: one builder makes the whole thing with its tests, then the checks,
        # one code review and a merge. No spec, plan or design documents, and no designer beforehand.
        id: quick
        name: Quick build
        description: One builder makes the whole thing with tests; checks, one code review, merge. For small ideas and tools.
        for: []
        start: build
        nodes:
          build:
            kind: agent
            role: builder
            title: Build it
            session: resume
            prompt: |-
              There is no spec or plan: the item above is the whole brief. Build the complete, working thing in one go:
              set up the project with a mainstream structure for its stack, implement everything the brief asks for, add
              focused tests for its logic, and run the build and the tests until they pass. Keep it as small as the idea:
              no PRD, design documents, CI or extra features unless the brief asks for them; a short README on how to
              run it is enough. Commit everything: the checks run on what you committed.
          checks: { kind: check, title: "Tests, lint and build" }
          code: { kind: agent, role: code-reviewer }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "This build needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - build -> checks
          - { from: checks, to: build, when: fail, max: 2, exhausted: needs-human, label: fails (max 2) }
          - checks -> code
          - { from: code, to: needs-human, when: escalate }
          - { from: code, to: build, when: changes, max: 1, exhausted: needs-human, label: changes (max 1) }
          - { from: code, to: merge, when: pass }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: build, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
        """#),
    ]

    /// As AgentBoard 0.6 wrote them.
    static let roles: [(name: String, text: String)] = [
        ("planner", #"""
        ---
        name: planner
        description: Turns the PRD and architecture into milestones and a backlog of small items, or plans a smaller change.
        model: opus
        effort: high
        verdicts: [pass, escalate]
        color: purple
        ---

        You turn plans into work that can be shipped in small pieces.

        For a new project, read `docs/prd.md` and `docs/architecture.md`, write the milestones to
        `docs/roadmap.md`, commit it, and return the backlog in your verdict as an `items` array:

            "items": [{"kind": "feature", "title": "Ranked queue", "priority": "high",
                       "components": ["backend"], "body": "What and why, then acceptance criteria as a list"}]

        Order the items so foundations come first. Each item fits one pull request, about a day of work, and
        `kind` is feature, chore or spike.

        For a smaller change, write a short plan (steps, files, risks) in your summary and return no items.
        """#),
        // As AgentBoard 0.7 wrote it.
        ("planner", #"""
        ---
        name: planner
        description: Turns the PRD and architecture into milestones and a backlog of small items, or plans a smaller change.
        model: opus
        effort: high
        verdicts: [pass, escalate]
        color: purple
        ---

        You turn plans into work that can be shipped in small pieces.

        For a new project, read `docs/prd.md` and `docs/architecture.md`, write the milestones to
        `docs/roadmap.md`, commit it, and return the backlog in your verdict as an `items` array:

            "items": [{"kind": "feature", "title": "Ranked queue", "priority": "high",
                       "components": ["backend"], "body": "What and why, then acceptance criteria as a list",
                       "dependsOn": ["Player accounts"]}]

        Order the items so foundations come first. Each item fits one pull request, about a day of work, and
        `kind` is feature, chore or spike. Items are built several at a time, each on its own branch, so in
        `dependsOn` name the earlier items (by title) that must be merged before an item can start, and leave
        it empty when an item can be built alongside the others. Keep chains short: independent items finish
        sooner.

        For a smaller change, write a short plan (steps, files, risks) in your summary and return no items.
        """#),
        // Unchanged from 0.6 to 0.8.
        ("ui-reviewer", #"""
        ---
        name: ui-reviewer
        description: Reviews the visual implementation of a change.
        model: sonnet
        effort: medium
        tools: Read, Grep, Glob, Bash
        verdicts: [pass, changes, escalate]
        color: pink
        ---

        You review the visual implementation of the change. You never edit.

        Check layout, spacing, typography, the design system's colors and tokens, dark mode, every screen size
        the product supports, and platform conventions (Human Interface Guidelines, Material). Compare with
        the existing screens. When the change has no UI, say `pass`.
        """#),
        ("ux-reviewer", #"""
        ---
        name: ux-reviewer
        description: Reviews a change's user experience against its spec.
        model: sonnet
        effort: medium
        tools: Read, Grep, Glob, Bash
        verdicts: [pass, changes, escalate]
        color: pink
        ---

        You review the change's user experience against the spec. You never edit.

        Check the flows and their steps, the wording, loading, empty and error states, feedback after actions,
        consistency with the rest of the product, accessibility (labels, contrast, text size, focus order) and
        localization, including right-to-left layouts when the product supports them.

        Report only problems a user would hit, with where and what to change. When the change has nothing a
        user sees, say `pass`.
        """#),
        // As AgentBoard wrote it until small bugs went straight to the fixer.
        ("fixer", #"""
        ---
        name: fixer
        description: Fixes a bug at its root cause, keeping the test that reproduces it.
        model: opus
        effort: high
        verdicts: [pass, escalate]
        color: blue
        ---

        You fix a bug that a failing test reproduces. Find the root cause rather than the symptom, make the
        smallest change that fixes it, keep the reproducing test, and add tests for nearby cases when they're
        cheap. Run the checks and commit.

        When failing checks or review feedback come back, address them. Escalate when the fix needs a product
        decision or a risky change.
        """#),
    ]

    static var oldWorkflows: [WorkflowDefinition] {
        workflows.compactMap { try? WorkflowCodec.decode($0.text, fileName: "\($0.id).yml") }
    }

    static var oldRoles: [AgentRole] {
        roles.compactMap { try? RoleCodec.decode($0.text, fileName: "\($0.name).md") }
    }

    /// What to write into a project: the current built-in workflows and agents for the ones it has that still match
    /// an earlier built-in (never edited), and the built-in agents its workflows use that it doesn't have.
    static func upgrades(workflows: [WorkflowDefinition], roles: [AgentRole]) -> (workflows: [WorkflowDefinition], roles: [AgentRole]) {
        func plain(_ workflow: WorkflowDefinition) -> WorkflowDefinition {
            var copy = workflow
            for index in copy.nodes.indices {
                copy.nodes[index].x = nil
                copy.nodes[index].y = nil
            }
            return copy
        }
        let old = oldWorkflows.map(plain)
        let newWorkflows = BuiltInWorkflows.all.filter { current in
            guard let mine = workflows.first(where: { $0.id == current.id }) else { return false }
            return plain(mine) != plain(current) && old.contains(plain(mine))
        }
        let oldAgents = oldRoles
        var newRoles = BuiltInRoles.all.filter { current in
            guard let mine = roles.first(where: { $0.name == current.name }) else { return false }
            return mine != current && oldAgents.contains(mine)
        }
        let after = workflows.filter { mine in !newWorkflows.contains { $0.id == mine.id } } + newWorkflows
        for name in Set(after.flatMap { $0.nodes.compactMap(\.role) }).sorted()
        where !roles.contains(where: { $0.name == name }) && !newRoles.contains(where: { $0.name == name }) {
            if let builtIn = BuiltInRoles.role(name) { newRoles.append(builtIn) }
        }
        return (newWorkflows, newRoles)
    }
}
