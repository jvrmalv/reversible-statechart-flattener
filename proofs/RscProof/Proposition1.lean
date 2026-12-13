/-
  Mechanized Proof of Proposition 1(a)-(b) (Session-Lifetime History Invariant
  and Generalized (R \ K) Backward-Liveness Strong Bisimulation) in Lean 4.

  Zero external dependencies (pure Lean 4 core).
  Zero `sorry`, zero `admit`, zero custom `axiom`s.
-/

namespace RscProof

open Classical

/-- Structural over-approximated edge in the guard-free control-configuration graph (V_C, E_C). -/
structure ControlEdge (Cfg Hist Var : Type) where
  src : Cfg
  dst : Cfg
  R_H : Hist → Prop
  K_H : Hist → Prop
  R_D_pre : Var → Prop
  K_D : Var → Prop

/--
  Concrete SCXML microstep rule.

  The locality fields express the operational read/must-kill dependencies of a microstep:
  - `guard_local`: transition selection / guard depends only on `readD`.
  - `dst_local` / `out_local`: target configuration (after history resolution) and
    emitted outputs depend only on `readD` and post-exit history on `readH`.
  - `data_kill_local`: variables in `mustKillD` are overwritten using only `readD` and `readH`.
  - `data_keep_local`: variables not in `mustKillD` retain or update their value using only
    their own pre-step value together with `readD` and `readH`.
-/
structure MicrostepRule (Cfg Node Hist Var Val HDom Act Out : Type) where
  src : Cfg
  act : Act
  guard : (Var → Val) → Prop
  exitSet : Node → Prop
  readH : Hist → Prop
  readD : Var → Prop
  mustKillD : Var → Prop
  dst : (Var → Val) → (Hist → Option HDom) → Cfg
  out : (Var → Val) → (Hist → Option HDom) → Out
  nextData : (Var → Val) → (Hist → Option HDom) → Var → Val
  guard_local :
    ∀ D₁ D₂, (∀ v, readD v → D₁ v = D₂ v) → (guard D₁ ↔ guard D₂)
  dst_local :
    ∀ D₁ D₂ η₁ η₂,
      (∀ v, readD v → D₁ v = D₂ v) →
      (∀ h, readH h → η₁ h = η₂ h) →
      dst D₁ η₁ = dst D₂ η₂
  out_local :
    ∀ D₁ D₂ η₁ η₂,
      (∀ v, readD v → D₁ v = D₂ v) →
      (∀ h, readH h → η₁ h = η₂ h) →
      out D₁ η₁ = out D₂ η₂
  data_kill_local :
    ∀ D₁ D₂ η₁ η₂ v,
      mustKillD v →
      (∀ u, readD u → D₁ u = D₂ u) →
      (∀ h, readH h → η₁ h = η₂ h) →
      nextData D₁ η₁ v = nextData D₂ η₂ v
  data_keep_local :
    ∀ D₁ D₂ η₁ η₂ v,
      ¬ mustKillD v →
      D₁ v = D₂ v →
      (∀ u, readD u → D₁ u = D₂ u) →
      (∀ h, readH h → η₁ h = η₂ h) →
      nextData D₁ η₁ v = nextData D₂ η₂ v

/-- Abstract statechart model with concrete semantics and structural graph (V_C, E_C). -/
structure StatechartModel where
  Cfg : Type
  Node : Type
  Hist : Type
  Var : Type
  Val : Type
  HDom : Type
  Act : Type
  Out : Type
  C₀ : Cfg
  D₀ : Var → Val
  P : Hist → Node
  ν : Hist → Cfg → HDom
  rules : MicrostepRule Cfg Node Hist Var Val HDom Act Out → Prop
  E_C : ControlEdge Cfg Hist Var → Prop
  readCond : Cfg → Var → Prop

/-- Concrete unprojected state (C, D, η) where `η h = none` represents `⊥`. -/
@[ext]
structure ConcreteState (M : StatechartModel) where
  cfg : M.Cfg
  data : M.Var → M.Val
  hist : M.Hist → Option M.HDom

/-- Initial unprojected state `(C₀, D₀, λ _, ⊥)`. -/
def initState (M : StatechartModel) : ConcreteState M :=
  { cfg := M.C₀
    data := M.D₀
    hist := fun _ => none }

/--
  Definition 1 (Session-lifetime exit update `U_exit`):
  updates `η'(h) = some (ν h C)` if `P h ∈ E`, otherwise preserves `η(h)`.
-/
noncomputable def U_exit (M : StatechartModel) (C : M.Cfg) (E : M.Node → Prop)
    (η : M.Hist → Option M.HDom) : M.Hist → Option M.HDom :=
  fun h => if E (M.P h) then some (M.ν h C) else η h

/-- Concrete step relation `Step s a o s'` executing exit-before-entry semantics. -/
inductive Step (M : StatechartModel) :
    ConcreteState M → M.Act → M.Out → ConcreteState M → Prop where
  | mk
      (r : MicrostepRule M.Cfg M.Node M.Hist M.Var M.Val M.HDom M.Act M.Out)
      (hRule : M.rules r)
      (s : ConcreteState M)
      (hSrc : r.src = s.cfg)
      (hGuard : r.guard s.data) :
      Step M s r.act (r.out s.data (U_exit M s.cfg r.exitSet s.hist))
        { cfg := r.dst s.data (U_exit M s.cfg r.exitSet s.hist)
          data := r.nextData s.data (U_exit M s.cfg r.exitSet s.hist)
          hist := U_exit M s.cfg r.exitSet s.hist }

/-- Reachable concrete states from `initState M`. -/
inductive Reachable (M : StatechartModel) : ConcreteState M → Prop where
  | init : Reachable M (initState M)
  | step {s s' : ConcreteState M} {a : M.Act} {o : M.Out} :
      Reachable M s → Step M s a o s' → Reachable M s'

/-- Concrete finite execution traces starting at `initState M`. -/
inductive ExecTrace (M : StatechartModel) : ConcreteState M → Type where
  | nil : ExecTrace M (initState M)
  | snoc
      {s s' : ConcreteState M} {a : M.Act} {o : M.Out}
      (tr : ExecTrace M s)
      (r : MicrostepRule M.Cfg M.Node M.Hist M.Var M.Val M.HDom M.Act M.Out)
      (hRule : M.rules r)
      (hSrc : r.src = s.cfg)
      (hGuard : r.guard s.data)
      (hAct : a = r.act)
      (hOut : o = r.out s.data (U_exit M s.cfg r.exitSet s.hist))
      (hNext : s' = { cfg := r.dst s.data (U_exit M s.cfg r.exitSet s.hist)
                      data := r.nextData s.data (U_exit M s.cfg r.exitSet s.hist)
                      hist := U_exit M s.cfg r.exitSet s.hist }) :
      ExecTrace M s'

theorem reachable_iff_nonempty_trace (M : StatechartModel) (s : ConcreteState M) :
    Reachable M s ↔ Nonempty (ExecTrace M s) := by
  constructor
  · intro hReach
    induction hReach with
    | init => exact ⟨.nil⟩
    | step _ hStep ih =>
      rcases ih with ⟨tr⟩
      cases hStep with
      | mk r hRule s₀ hSrc hGuard =>
        exact ⟨.snoc tr r hRule hSrc hGuard rfl rfl rfl⟩
  · rintro ⟨tr⟩
    induction tr with
    | nil => exact .init
    | snoc _ r hRule hSrc hGuard hAct hOut hNext ih =>
      subst hAct hOut hNext
      exact .step ih (.mk r hRule _ hSrc hGuard)

/-- Whether parent `P h` was exited by at least one step along `tr`. -/
def EverExited {M : StatechartModel} (h : M.Hist) :
    {s : ConcreteState M} → ExecTrace M s → Prop
  | _, .nil => False
  | _, .snoc tr r _ _ _ _ _ _ => r.exitSet (M.P h) ∨ EverExited h tr

/-- Pre-step configuration `C_x` of the most recent step along `tr` exiting `P h`. -/
noncomputable def lastExitCfg? {M : StatechartModel} (h : M.Hist) :
    {s : ConcreteState M} → ExecTrace M s → Option M.Cfg
  | _, .nil => none
  | _, @ExecTrace.snoc _ s _ _ _ tr r _ _ _ _ _ _ =>
      if r.exitSet (M.P h) then some s.cfg else lastExitCfg? h tr

/--
  Proposition 1(a) — Equational form:
  along any trace from `(C₀, D₀, λ _, ⊥)`, `η(h)` equals `(lastExitCfg? h tr).map (M.ν h)`.
-/
theorem prop1a_session_invariant_eq (M : StatechartModel)
    {s : ConcreteState M} (tr : ExecTrace M s) (h : M.Hist) :
    s.hist h = (lastExitCfg? h tr).map (M.ν h) := by
  induction tr with
  | nil =>
    rfl
  | @snoc s s' a o tr r hRule hSrc hGuard hAct hOut hNext ih =>
    subst hNext
    change U_exit M s.cfg r.exitSet s.hist h =
      (if r.exitSet (M.P h) then some s.cfg else lastExitCfg? h tr).map (M.ν h)
    unfold U_exit
    by_cases hExit : r.exitSet (M.P h)
    · simp [hExit]
    · simp [hExit, ih]

theorem lastExitCfg_none_iff_not_everExited {M : StatechartModel} (h : M.Hist)
    {s : ConcreteState M} (tr : ExecTrace M s) :
    lastExitCfg? h tr = none ↔ ¬ EverExited h tr := by
  induction tr with
  | nil =>
    simp [lastExitCfg?, EverExited]
  | @snoc s s' a o tr r _ _ _ _ _ _ ih =>
    unfold lastExitCfg? EverExited
    by_cases hExit : r.exitSet (M.P h)
    · simp [hExit]
    · simp [hExit, ih]

/--
  Proposition 1(a) (Session-lifetime invariant):
  for every trace reaching `(C, D, η)` and every history register `h`, either `P h` was
  never exited along the trace (`η(h) = ⊥`), or `η(h) = some (ν h C_x)` where `C_x` is
  the source configuration of the most recent step exiting `P h`.
-/
theorem prop1a_session_invariant (M : StatechartModel)
    {s : ConcreteState M} (tr : ExecTrace M s) (h : M.Hist) :
    (¬ EverExited h tr ∧ s.hist h = none) ∨
    (EverExited h tr ∧ ∃ C_x, lastExitCfg? h tr = some C_x ∧ s.hist h = some (M.ν h C_x)) := by
  have hEq := prop1a_session_invariant_eq M tr h
  by_cases hEx : EverExited h tr
  · right
    refine ⟨hEx, ?_⟩
    cases hLast : lastExitCfg? h tr with
    | none =>
      exfalso
      exact ((lastExitCfg_none_iff_not_everExited h tr).mp hLast) hEx
    | some C_x =>
      refine ⟨C_x, rfl, ?_⟩
      simpa [hLast] using hEq
  · left
    refine ⟨hEx, ?_⟩
    have hNone : lastExitCfg? h tr = none :=
      (lastExitCfg_none_iff_not_everExited h tr).mpr hEx
    simpa [hNone] using hEq

/-- Reachability wrapper for Proposition 1(a). -/
theorem prop1a_reachable (M : StatechartModel) {s : ConcreteState M}
    (hReach : Reachable M s) :
    ∃ tr : ExecTrace M s, ∀ h : M.Hist,
      (¬ EverExited h tr ∧ s.hist h = none) ∨
      (EverExited h tr ∧ ∃ C_x, lastExitCfg? h tr = some C_x ∧ s.hist h = some (M.ν h C_x)) := by
  rcases (reachable_iff_nonempty_trace M s).mp hReach with ⟨tr⟩
  exact ⟨tr, fun h => prop1a_session_invariant M tr h⟩

/-! ## Proposition 1(b): Generalized (R \ K) Backward Liveness & Strong Bisimulation -/

/--
  Structural over-approximation hypothesis: every concrete enabled rule firing
  at `s` induces an edge `e ∈ E_C` over-approximating reads (`R_H`, `R_D_pre`)
  and under-approximating must-kills (`K_H`, `K_D`).
-/
def OverApproximates (M : StatechartModel) : Prop :=
  ∀ (r : MicrostepRule M.Cfg M.Node M.Hist M.Var M.Val M.HDom M.Act M.Out)
    (s : ConcreteState M),
    M.rules r → r.src = s.cfg → r.guard s.data →
    let η' := U_exit M s.cfg r.exitSet s.hist
    ∃ e, M.E_C e ∧
      e.src = s.cfg ∧
      e.dst = r.dst s.data η' ∧
      (∀ h, r.readH h → e.R_H h) ∧
      (∀ h, e.K_H h → r.exitSet (M.P h)) ∧
      (∀ v, r.readD v → M.readCond s.cfg v ∨ e.R_D_pre v) ∧
      (∀ v, e.K_D v → r.mustKillD v)

/-- Soundness predicate for history backward liveness `Live_H(C)`. -/
def LiveHSound (M : StatechartModel) (LiveH : M.Cfg → M.Hist → Prop) : Prop :=
  ∀ e, M.E_C e →
    (∀ h, e.R_H h → ¬ e.K_H h → LiveH e.src h) ∧
    (∀ h, LiveH e.dst h → ¬ e.K_H h → LiveH e.src h)

/-- Soundness predicate for data backward liveness `Live_D(C)`. -/
def LiveDSound (M : StatechartModel) (LiveD : M.Cfg → M.Var → Prop) : Prop :=
  (∀ C v, M.readCond C v → LiveD C v) ∧
  (∀ e, M.E_C e →
    (∀ v, e.R_D_pre v → LiveD e.src v) ∧
    (∀ v, LiveD e.dst v → ¬ e.K_D v → LiveD e.src v))

/-- Generalized `(R \ K)` backward-liveness step operator for history registers. -/
def backwardStepH (M : StatechartModel)
    (L : M.Cfg → M.Hist → Prop) (C : M.Cfg) (h : M.Hist) : Prop :=
  ∃ e, M.E_C e ∧ e.src = C ∧
    ((e.R_H h ∧ ¬ e.K_H h) ∨ (L e.dst h ∧ ¬ e.K_H h))

/-- Generalized backward-liveness step operator for guard-relevant data variables. -/
def backwardStepD (M : StatechartModel)
    (L : M.Cfg → M.Var → Prop) (C : M.Cfg) (v : M.Var) : Prop :=
  M.readCond C v ∨
  ∃ e, M.E_C e ∧ e.src = C ∧
    (e.R_D_pre v ∨ (L e.dst v ∧ ¬ e.K_D v))

/-- Monotonicity predicate on relation transformers `Cfg → ι → Prop`. -/
def MonotoneRel {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop)) : Prop :=
  ∀ L₁ L₂, (∀ c x, L₁ c x → L₂ c x) → (∀ c x, F L₁ c x → F L₂ c x)

theorem backwardStepH_mono (M : StatechartModel) : MonotoneRel (backwardStepH M) := by
  intro L₁ L₂ hSub c h hStep
  rcases hStep with ⟨e, hE, hSrc, hDisj⟩
  refine ⟨e, hE, hSrc, ?_⟩
  rcases hDisj with hRead | ⟨hLive, hNotK⟩
  · exact Or.inl hRead
  · exact Or.inr ⟨hSub e.dst h hLive, hNotK⟩

theorem backwardStepD_mono (M : StatechartModel) : MonotoneRel (backwardStepD M) := by
  intro L₁ L₂ hSub c v hStep
  rcases hStep with hCond | ⟨e, hE, hSrc, hDisj⟩
  · exact Or.inl hCond
  · refine Or.inr ⟨e, hE, hSrc, ?_⟩
    rcases hDisj with hRead | ⟨hLive, hNotK⟩
    · exact Or.inl hRead
    · exact Or.inr ⟨hSub e.dst v hLive, hNotK⟩

/-- Knaster-Tarski least fixpoint of a monotone transformer on `Cfg → ι → Prop`. -/
def lfpRel {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop)) : Cfg → ι → Prop :=
  fun c x => ∀ S : Cfg → ι → Prop, (∀ c' y, F S c' y → S c' y) → S c x

theorem lfpRel_least {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop))
    (S : Cfg → ι → Prop) (hPre : ∀ c x, F S c x → S c x) :
    ∀ c x, lfpRel F c x → S c x :=
  fun _ _ hLfp => hLfp S hPre

theorem lfpRel_prefixpoint {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop))
    (hMono : MonotoneRel F) :
    ∀ c x, F (lfpRel F) c x → lfpRel F c x := by
  intro c x hF S hPre
  apply hPre
  apply hMono (lfpRel F) S
  · exact lfpRel_least F S hPre
  · exact hF

theorem lfpRel_postfixpoint {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop))
    (hMono : MonotoneRel F) :
    ∀ c x, lfpRel F c x → F (lfpRel F) c x := by
  intro c x hLfp
  apply hLfp (F (lfpRel F))
  intro c' y hFF
  exact hMono (F (lfpRel F)) (lfpRel F) (lfpRel_prefixpoint F hMono) c' y hFF

theorem lfpRel_fixpoint {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop))
    (hMono : MonotoneRel F) :
    F (lfpRel F) = lfpRel F := by
  funext c x
  exact propext ⟨lfpRel_prefixpoint F hMono c x, lfpRel_postfixpoint F hMono c x⟩

theorem lfp_liveH_sound (M : StatechartModel) :
    LiveHSound M (lfpRel (backwardStepH M)) := by
  intro e hE
  constructor
  · intro h hR hNotK
    apply lfpRel_prefixpoint (backwardStepH M) (backwardStepH_mono M)
    exact ⟨e, hE, rfl, Or.inl ⟨hR, hNotK⟩⟩
  · intro h hLive hNotK
    apply lfpRel_prefixpoint (backwardStepH M) (backwardStepH_mono M)
    exact ⟨e, hE, rfl, Or.inr ⟨hLive, hNotK⟩⟩

theorem lfp_liveD_sound (M : StatechartModel) :
    LiveDSound M (lfpRel (backwardStepD M)) := by
  constructor
  · intro C v hCond
    apply lfpRel_prefixpoint (backwardStepD M) (backwardStepD_mono M)
    exact Or.inl hCond
  · intro e hE
    constructor
    · intro v hR
      apply lfpRel_prefixpoint (backwardStepD M) (backwardStepD_mono M)
      exact Or.inr ⟨e, hE, rfl, Or.inl hR⟩
    · intro v hLive hNotK
      apply lfpRel_prefixpoint (backwardStepD M) (backwardStepD_mono M)
      exact Or.inr ⟨e, hE, rfl, Or.inr ⟨hLive, hNotK⟩⟩

/-- Finite-step Kleene iteration from `⊥` for iterative worklist soundness. -/
def kleeneIter {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop)) :
    Nat → Cfg → ι → Prop
  | 0 => fun _ _ => False
  | n + 1 => F (kleeneIter F n)

theorem kleene_le_lfp {Cfg ι : Type} (F : (Cfg → ι → Prop) → (Cfg → ι → Prop))
    (hMono : MonotoneRel F) :
    ∀ n c x, kleeneIter F n c x → lfpRel F c x := by
  intro n
  induction n with
  | zero =>
    intro c x hFalse
    exact False.elim hFalse
  | succ n ih =>
    intro c x hStep
    apply lfpRel_prefixpoint F hMono
    exact hMono (kleeneIter F n) (lfpRel F) ih c x hStep

theorem kleene_stable_soundH (M : StatechartModel) (n : Nat)
    (hStable : ∀ c h, kleeneIter (backwardStepH M) (n + 1) c h →
      kleeneIter (backwardStepH M) n c h) :
    LiveHSound M (kleeneIter (backwardStepH M) n) := by
  intro e hE
  constructor
  · intro h hR hNotK
    exact hStable e.src h ⟨e, hE, rfl, Or.inl ⟨hR, hNotK⟩⟩
  · intro h hLive hNotK
    exact hStable e.src h ⟨e, hE, rfl, Or.inr ⟨hLive, hNotK⟩⟩

theorem kleene_stable_soundD (M : StatechartModel) (n : Nat)
    (hStable : ∀ c v, kleeneIter (backwardStepD M) (n + 1) c v →
      kleeneIter (backwardStepD M) n c v) :
    LiveDSound M (kleeneIter (backwardStepD M) n) := by
  constructor
  · intro C v hCond
    exact hStable C v (Or.inl hCond)
  · intro e hE
    constructor
    · intro v hR
      exact hStable e.src v (Or.inr ⟨e, hE, rfl, Or.inl hR⟩)
    · intro v hLive hNotK
      exact hStable e.src v (Or.inr ⟨e, hE, rfl, Or.inr ⟨hLive, hNotK⟩⟩)

/-- Projected state `(C, D|_{Live_D(C)}, η|_{Live_H(C)})`. -/
@[ext]
structure ProjectedState (M : StatechartModel) where
  cfg : M.Cfg
  liveData : M.Var → Option M.Val
  liveHist : M.Hist → Option (Option M.HDom)

/-- Projection map `π(C, D, η) = (C, D|_{Live_D(C)}, η|_{Live_H(C)})`. -/
noncomputable def π (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (s : ConcreteState M) : ProjectedState M :=
  { cfg := s.cfg
    liveData := fun v => if LiveD s.cfg v then some (s.data v) else none
    liveHist := fun h => if LiveH s.cfg h then some (s.hist h) else none }

theorem proj_eq_iff (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (s₁ s₂ : ConcreteState M) :
    π M LiveH LiveD s₁ = π M LiveH LiveD s₂ ↔
      s₁.cfg = s₂.cfg ∧
      (∀ v, LiveD s₁.cfg v → s₁.data v = s₂.data v) ∧
      (∀ h, LiveH s₁.cfg h → s₁.hist h = s₂.hist h) := by
  constructor
  · intro hPi
    have hCfg : s₁.cfg = s₂.cfg := congrArg ProjectedState.cfg hPi
    refine ⟨hCfg, ?_, ?_⟩
    · intro v hv
      have hFun := congrFun (congrArg ProjectedState.liveData hPi) v
      dsimp [π] at hFun
      have hv2 : LiveD s₂.cfg v := hCfg ▸ hv
      simp only [hv, hv2, ↓reduceIte] at hFun
      exact Option.some.inj hFun
    · intro h hh
      have hFun := congrFun (congrArg ProjectedState.liveHist hPi) h
      dsimp [π] at hFun
      have hh2 : LiveH s₂.cfg h := hCfg ▸ hh
      simp only [hh, hh2, ↓reduceIte] at hFun
      exact Option.some.inj hFun
  · rintro ⟨hCfg, hData, hHist⟩
    apply ProjectedState.ext
    · exact hCfg
    · funext v
      dsimp [π]
      by_cases hv : LiveD s₁.cfg v
      · have hv2 : LiveD s₂.cfg v := hCfg ▸ hv
        simp only [hv, hv2, ↓reduceIte, hData v hv]
      · have hv2 : ¬ LiveD s₂.cfg v := by simpa [hCfg] using hv
        simp only [hv, hv2, ↓reduceIte]
    · funext h
      dsimp [π]
      by_cases hh : LiveH s₁.cfg h
      · have hh2 : LiveH s₂.cfg h := hCfg ▸ hh
        simp only [hh, hh2, ↓reduceIte, hHist h hh]
      · have hh2 : ¬ LiveH s₂.cfg h := by simpa [hCfg] using hh
        simp only [hh, hh2, ↓reduceIte]

/-- Forward simulation step for `π`-equivalent states. -/
theorem prop1b_strong_bisimulation_fwd (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (hApprox : OverApproximates M)
    (hSoundH : LiveHSound M LiveH)
    (hSoundD : LiveDSound M LiveD)
    {s₁ s₂ s₁' : ConcreteState M} {a : M.Act} {o : M.Out}
    (hPi : π M LiveH LiveD s₁ = π M LiveH LiveD s₂)
    (hStep : Step M s₁ a o s₁') :
    ∃ s₂', Step M s₂ a o s₂' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂' := by
  rcases (proj_eq_iff M LiveH LiveD s₁ s₂).mp hPi with ⟨hCfg, hData, hHist⟩
  cases hStep with
  | mk r hRule _ hSrc hGuard₁ =>
    rcases hApprox r s₁ hRule hSrc hGuard₁ with
      ⟨e, hE, hESrc, hEDst, hSubRH, hSubKH, hSubRD, hSubKD⟩
    have hAgreeD : ∀ v, r.readD v → s₁.data v = s₂.data v := by
      intro v hvRead
      have hLive : LiveD s₁.cfg v := by
        rcases hSubRD v hvRead with hCond | hPre
        · exact hSoundD.1 s₁.cfg v hCond
        · rw [← hESrc]
          exact (hSoundD.2 e hE).1 v hPre
      exact hData v hLive
    have hGuard₂ : r.guard s₂.data := (r.guard_local s₁.data s₂.data hAgreeD).mp hGuard₁
    let η₁' := U_exit M s₁.cfg r.exitSet s₁.hist
    let η₂' := U_exit M s₂.cfg r.exitSet s₂.hist
    have hAgreeH : ∀ h, r.readH h → η₁' h = η₂' h := by
      intro h hhRead
      have hRH : e.R_H h := hSubRH h hhRead
      by_cases hKH : e.K_H h
      · have hExit : r.exitSet (M.P h) := hSubKH h hKH
        dsimp [η₁', η₂', U_exit]
        simp only [hExit, ↓reduceIte, hCfg]
      · have hLive : LiveH s₁.cfg h := by
          rw [← hESrc]
          exact (hSoundH e hE).1 h hRH hKH
        have hPreEq : s₁.hist h = s₂.hist h := hHist h hLive
        dsimp [η₁', η₂', U_exit]
        rw [hCfg, hPreEq]
    have hDstEq : r.dst s₁.data η₁' = r.dst s₂.data η₂' :=
      r.dst_local s₁.data s₂.data η₁' η₂' hAgreeD hAgreeH
    have hOutEq : r.out s₁.data η₁' = r.out s₂.data η₂' :=
      r.out_local s₁.data s₂.data η₁' η₂' hAgreeD hAgreeH
    let s₂' : ConcreteState M :=
      { cfg := r.dst s₂.data η₂'
        data := r.nextData s₂.data η₂'
        hist := η₂' }
    refine ⟨s₂', ?_, ?_⟩
    · rw [hOutEq]
      exact Step.mk r hRule s₂ (hCfg ▸ hSrc) hGuard₂
    · apply (proj_eq_iff M LiveH LiveD _ s₂').mpr
      refine ⟨hDstEq, ?_, ?_⟩
      · intro v hvLive'
        have hvDst : LiveD e.dst v := by simpa [hEDst] using hvLive'
        by_cases hKD : e.K_D v
        · exact r.data_kill_local s₁.data s₂.data η₁' η₂' v
            (hSubKD v hKD) hAgreeD hAgreeH
        · by_cases hKill : r.mustKillD v
          · exact r.data_kill_local s₁.data s₂.data η₁' η₂' v
              hKill hAgreeD hAgreeH
          · have hvSrc : LiveD s₁.cfg v := by
              rw [← hESrc]
              exact (hSoundD.2 e hE).2 v hvDst hKD
            exact r.data_keep_local s₁.data s₂.data η₁' η₂' v
              hKill (hData v hvSrc) hAgreeD hAgreeH
      · intro h hhLive'
        have hhDst : LiveH e.dst h := by simpa [hEDst] using hhLive'
        by_cases hKH : e.K_H h
        · have hExit : r.exitSet (M.P h) := hSubKH h hKH
          dsimp [s₂', η₁', η₂', U_exit]
          simp only [hExit, ↓reduceIte, hCfg]
        · have hhSrc : LiveH s₁.cfg h := by
            rw [← hESrc]
            exact (hSoundH e hE).2 h hhDst hKH
          have hPreEq : s₁.hist h = s₂.hist h := hHist h hhSrc
          dsimp [s₂', η₁', η₂', U_exit]
          rw [hCfg, hPreEq]

/-- Symmetric simulation step for `π`-equivalent states. -/
theorem prop1b_strong_bisimulation_symm (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (hApprox : OverApproximates M)
    (hSoundH : LiveHSound M LiveH)
    (hSoundD : LiveDSound M LiveD)
    {s₁ s₂ s₂' : ConcreteState M} {a : M.Act} {o : M.Out}
    (hPi : π M LiveH LiveD s₁ = π M LiveH LiveD s₂)
    (hStep : Step M s₂ a o s₂') :
    ∃ s₁', Step M s₁ a o s₁' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂' := by
  rcases prop1b_strong_bisimulation_fwd M LiveH LiveD hApprox hSoundH hSoundD hPi.symm hStep with
    ⟨s₁', hStep₁, hPi'⟩
  exact ⟨s₁', hStep₁, hPi'.symm⟩

/--
  Proposition 1(b) (Generalized `(R \ K)` backward-liveness strong bisimulation):
  for any sound `Live_H` and `Live_D`, the projection `π(C, D, η) = (C, D|_{Live_D(C)}, η|_{Live_H(C)})`
  induces a strong bisimulation (in both directions).
-/
theorem prop1b_strong_bisimulation (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (hApprox : OverApproximates M)
    (hSoundH : LiveHSound M LiveH)
    (hSoundD : LiveDSound M LiveD) :
    (∀ s₁ s₂ a o s₁',
      π M LiveH LiveD s₁ = π M LiveH LiveD s₂ →
      Step M s₁ a o s₁' →
      ∃ s₂', Step M s₂ a o s₂' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂') ∧
    (∀ s₁ s₂ a o s₂',
      π M LiveH LiveD s₁ = π M LiveH LiveD s₂ →
      Step M s₂ a o s₂' →
      ∃ s₁', Step M s₁ a o s₁' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂') :=
  ⟨fun _ _ _ _ _ hPi hStep =>
     prop1b_strong_bisimulation_fwd M LiveH LiveD hApprox hSoundH hSoundD hPi hStep,
   fun _ _ _ _ _ hPi hStep =>
     prop1b_strong_bisimulation_symm M LiveH LiveD hApprox hSoundH hSoundD hPi hStep⟩

/-- Projected quotient step relation induced by `π`. -/
def ProjStep (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (q : ProjectedState M) (a : M.Act) (o : M.Out) (q' : ProjectedState M) : Prop :=
  ∃ s s' : ConcreteState M,
    π M LiveH LiveD s = q ∧ Step M s a o s' ∧ π M LiveH LiveD s' = q'

/--
  Explicit strong bisimulation between the unprojected concrete product `(ConcreteState M, Step M)`
  and the `(Live_H, Live_D)`-projected machine `(ProjectedState M, ProjStep M LiveH LiveD)`.
-/
theorem prop1b_projected_machine_bisimulation (M : StatechartModel)
    (LiveH : M.Cfg → M.Hist → Prop)
    (LiveD : M.Cfg → M.Var → Prop)
    (hApprox : OverApproximates M)
    (hSoundH : LiveHSound M LiveH)
    (hSoundD : LiveDSound M LiveD) :
    let R : ConcreteState M → ProjectedState M → Prop := fun s q => π M LiveH LiveD s = q
    R (initState M) (π M LiveH LiveD (initState M)) ∧
    (∀ s q a o s', R s q → Step M s a o s' →
      ∃ q', ProjStep M LiveH LiveD q a o q' ∧ R s' q') ∧
    (∀ s q a o q', R s q → ProjStep M LiveH LiveD q a o q' →
      ∃ s', Step M s a o s' ∧ R s' q') := by
  refine ⟨rfl, ?_, ?_⟩
  · intro s q a o s' hR hStep
    refine ⟨π M LiveH LiveD s', ⟨s, s', hR, hStep, rfl⟩, rfl⟩
  · rintro s q a o q' hR ⟨s₀, s₀', hPi₀, hStep₀, hPi₀'⟩
    have hPi : π M LiveH LiveD s₀ = π M LiveH LiveD s := hPi₀.trans hR.symm
    rcases prop1b_strong_bisimulation_fwd M LiveH LiveD hApprox hSoundH hSoundD hPi hStep₀ with
      ⟨s', hStep, hPi'⟩
    exact ⟨s', hStep, hPi'.symm.trans hPi₀'⟩

/--
  Least-fixpoint instantiation of Proposition 1(b):
  the least fixpoints `lfpRel (backwardStepH M)` and `lfpRel (backwardStepD M)`
  automatically yield a strong bisimulation under `OverApproximates M` alone.
-/
theorem prop1b_lfp_strong_bisimulation (M : StatechartModel)
    (hApprox : OverApproximates M) :
    let LiveH := lfpRel (backwardStepH M)
    let LiveD := lfpRel (backwardStepD M)
    (∀ s₁ s₂ a o s₁',
      π M LiveH LiveD s₁ = π M LiveH LiveD s₂ →
      Step M s₁ a o s₁' →
      ∃ s₂', Step M s₂ a o s₂' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂') ∧
    (∀ s₁ s₂ a o s₂',
      π M LiveH LiveD s₁ = π M LiveH LiveD s₂ →
      Step M s₂ a o s₂' →
      ∃ s₁', Step M s₁ a o s₁' ∧ π M LiveH LiveD s₁' = π M LiveH LiveD s₂') :=
  prop1b_strong_bisimulation M
    (lfpRel (backwardStepH M))
    (lfpRel (backwardStepD M))
    hApprox
    (lfp_liveH_sound M)
    (lfp_liveD_sound M)

end RscProof
