import Foundation

/// The starter workflows, written into `.agentboard/workflows/` when a project is set up.
enum BuiltInWorkflows {
    static let files: [(id: String, text: String)] = [
        ("feature", #"""
        # A spec, a build, then the checks and four reviews in parallel, then an approver. Changes and failing
        # checks go back to the builder at most twice; after that, or when the approver escalates, the run waits
        # for you. The merge brings in the latest main first; conflicts go to the merge resolver. A small feature
        # skips the spec, the security, UX and UI reviews and the approver; a medium one skips the approver.
        id: feature
        name: Feature
        description: Spec writer, builder, then checks with security, UX, UI and code reviews in parallel, then an approver.
        for: [feature]
        start: spec
        nodes:
          spec: { kind: agent, role: spec-writer, sizes: [medium, large] }
          build: { kind: agent, role: builder, session: resume }
          checks: { kind: check, title: "Tests, lint and build" }
          security: { kind: agent, role: security-reviewer, sizes: [medium, large] }
          ux: { kind: agent, role: ux-reviewer, sizes: [medium, large] }
          ui: { kind: agent, role: ui-reviewer, title: UI design, sizes: [medium, large] }
          code: { kind: agent, role: code-reviewer }
          reviews: { kind: join, title: Wait for the checks and reviews, wait: all }
          approver: { kind: agent, role: approver, sizes: [large] }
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
        # Triage, a failing test, a fix that loops on failing checks, two reviews, then an approver. A small bug
        # goes straight to the fixer, who writes the failing test, and gets one code review; a medium one skips
        # the approver.
        id: bug
        name: Bug
        description: Triage, reproduce with a failing test, fix, checks, code and regression reviews, approver.
        for: [bug]
        start: triage
        nodes:
          triage: { kind: agent, role: triage, sizes: [medium, large] }
          triage-gate: { kind: human, title: Needs info, ask: "Triage needs more information or doesn't think this is a bug. Approve to fix it anyway, send it back with the details, or reject it." }
          reproduce: { kind: agent, role: reproducer, sizes: [medium, large] }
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

        ("idea", #"""
        # From an idea to a running project: a PRD you approve, an architecture reviewed for security and
        # delivery that you approve, a backlog, a skeleton that passes its checks, then every backlog item
        # through its own workflow, three at a time, each starting once the items it depends on are merged.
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
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          factory: { kind: workflow, title: Build the backlog, workflow: children, parallel: 3 }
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
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: scaffold, when: fail, max: 1, exhausted: skeleton-gate, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: skeleton-gate }
          - { from: resolve, to: skeleton-gate, when: escalate }
          - factory -> done
        """#),

        ("chore", #"""
        # Small, well-understood work: plan, build, checks, one code review. A small chore skips the plan.
        id: chore
        name: Chore
        description: Plan, build, checks and a code review, for refactors and maintenance.
        for: [chore]
        start: plan
        nodes:
          plan: { kind: agent, role: planner, title: Plan, sizes: [medium, large] }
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

        ("quick", #"""
        # Small ideas and tools, built in one go: one builder makes the whole thing with its tests, then the checks
        # and one code review side by side, and a merge. No spec, plan or design documents, and no designer beforehand.
        id: quick
        name: Quick build
        description: One builder makes the whole thing with tests; checks and one code review side by side, merge. For small ideas and tools.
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
          reviews: { kind: join, title: Wait for the checks and the review, wait: all }
          merge: { kind: git, title: Merge to main, action: merge }
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
          needs-human: { kind: human, title: Needs you, ask: "This build needs your decision. Approve to merge, send it back with a note, or reject it." }
          done: { kind: end }
          stopped: { kind: end, title: Stopped, outcome: cancelled }
        edges:
          - build -> checks, code
          - checks, code -> reviews
          - { from: reviews, to: needs-human, when: any(escalate), label: escalated }
          - { from: reviews, to: build, when: "any(changes|fail)", max: 2, exhausted: needs-human, label: changes or failing checks (max 2) }
          - { from: reviews, to: merge, when: all(pass), label: all pass }
          - { from: needs-human, to: merge, when: approved, label: /factory approve }
          - { from: needs-human, to: build, when: sent-back, label: Send back }
          - { from: needs-human, to: stopped, when: rejected, label: Reject }
          - merge -> done
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: build, when: fail, max: 1, exhausted: needs-human, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: needs-human }
          - { from: resolve, to: needs-human, when: escalate }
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
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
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
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: prepare, when: fail, max: 1, exhausted: gate, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: gate }
          - { from: resolve, to: gate, when: escalate }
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
          resolve: { kind: agent, role: merge-resolver, title: Resolve conflicts with main }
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
          - { from: merge, to: resolve, when: conflict, label: conflicts with main }
          - { from: merge, to: fix, when: fail, max: 1, exhausted: gate, label: checks fail with main }
          - { from: resolve, to: merge, when: pass, max: 3, exhausted: gate }
          - { from: resolve, to: gate, when: escalate }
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
    ]

    static var all: [WorkflowDefinition] {
        files.compactMap { file in Log.attempt("The built-in workflow \(file.id) doesn't parse") { try WorkflowCodec.decode(file.text, fileName: "\(file.id).yml") } }
    }
}
