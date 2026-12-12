---- MODULE Inc ----
EXTENDS Naturals
(* --algorithm Inc {
  variables x = 0;
  process (P \in 1..2)
  variables y = 0; {
    a: y := x;
    b: x := y + 1;
  }
} *)
\* BEGIN TRANSLATION
VARIABLES x, pc, y

vars == << x, pc, y >>

ProcSet == (1..2)

Init == (* Global variables *)
        /\ x = 0
        (* Process P *)
        /\ y = [self \in 1..2 |-> 0]
        /\ pc = [self \in ProcSet |-> "a"]

a(self) == /\ pc[self] = "a"
           /\ y' = [y EXCEPT ![self] = x]
           /\ pc' = [pc EXCEPT ![self] = "b"]
           /\ x' = x

b(self) == /\ pc[self] = "b"
           /\ x' = y[self] + 1
           /\ pc' = [pc EXCEPT ![self] = "Done"]
           /\ y' = y

P(self) == a(self) \/ b(self)

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == /\ \A self \in ProcSet: pc[self] = "Done"
               /\ UNCHANGED vars

Next == (\E self \in 1..2: P(self))
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(\A self \in ProcSet: pc[self] = "Done")

\* END TRANSLATION
Bound == x <= 2
====
