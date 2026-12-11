---- MODULE Asserts ----
EXTENDS Naturals, TLC
VARIABLE x
Init == x = 0
Next == /\ x < 5
        /\ Assert(x < 2, "x reached 2")
        /\ x' = x + 1
Spec == Init /\ [][Next]_x
====
