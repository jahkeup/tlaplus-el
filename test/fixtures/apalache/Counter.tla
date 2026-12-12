---- MODULE Counter ----
EXTENDS Naturals
CONSTANT
  \* @type: Int;
  Max
VARIABLE
  \* @type: Int;
  x
Init == x = 0
Next == x < Max /\ x' = x + 1
Spec == Init /\ [][Next]_x
TypeOK == x \in 0..Max
Small == x < 2
\* Inductive: holds initially and is preserved by Next.
IndInv == TypeOK
\* Holds in every reachable state for Max < 2 only, and is not inductive.
NotInductive == TypeOK /\ x < 2
Safe == x <= Max
====
