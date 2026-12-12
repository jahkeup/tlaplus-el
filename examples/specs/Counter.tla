---------------------------- MODULE Counter ----------------------------
(* A bounded counter: the example project of tlaplus.el.             *)
EXTENDS Naturals

CONSTANT
  \* @type: Int;
  Max

VARIABLE
  \* @type: Int;
  x

TypeOK == x \in 0..Max

Init == x = 0

Next == /\ x < Max
        /\ x' = x + 1

Spec == Init /\ [][Next]_x

\* Holds in every reachable state.
Bounded == x <= Max

\* Deliberately too strong: false once x reaches 2 (see the tour, step 7).
Small == x < 2

\* Inductive, so Apalache can prove Bounded for every Max: C-c C-t v.
IndInv == TypeOK
=============================================================================
