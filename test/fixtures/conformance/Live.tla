---- MODULE Live ----
EXTENDS Naturals
VARIABLE x
Init == x = 0
Next == x < 3 /\ x' = x + 1
\* No fairness: the behavior may stutter forever before reaching 3.
Spec == Init /\ [][Next]_x
Reaches3 == <>(x = 3)
====
