---------------------------- MODULE Counter ----------------------------
(* A bounded counter used by the tlaplus.el test suite. *)
EXTENDS Naturals, TLC

CONSTANT Max
VARIABLE x

TypeOK == x \in 0..Max

Init == x = 0

Next == /\ x < Max
        /\ x' = x + 1

Spec == Init /\ [][Next]_x

\* Holds in every reachable state.
Bounded == x <= Max
=============================================================================
Notes after the module are ignored by SANY.
