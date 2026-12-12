---- MODULE Euclid ----
EXTENDS Naturals, TLC
CONSTANT N

(* --algorithm Euclid
variables u = 24, v \in 1..N, v_ini = v;
begin
    Loop:
        while u # 0 do
            if u < v then
                u := v || v := u;
            end if;
            Sub: u := u - v;
        end while;
        assert v = v_ini;
end algorithm; *)
\* BEGIN TRANSLATION
VARIABLES u, v, v_ini, pc

vars == << u, v, v_ini, pc >>

Init == (* Global variables *)
        /\ u = 24
        /\ v \in 1..N
        /\ v_ini = v
        /\ pc = "Loop"

Loop == /\ pc = "Loop"
        /\ IF u # 0
              THEN /\ IF u < v
                         THEN /\ /\ u' = v
                                 /\ v' = u
                         ELSE /\ TRUE
                              /\ UNCHANGED << u, v >>
                   /\ pc' = "Sub"
              ELSE /\ Assert(v = v_ini, 
                             "Failure of assertion at line 15, column 9.")
                   /\ pc' = "Done"
                   /\ UNCHANGED << u, v >>
        /\ v_ini' = v_ini

Sub == /\ pc = "Sub"
       /\ u' = u - v
       /\ pc' = "Loop"
       /\ UNCHANGED << v, v_ini >>

(* Allow infinite stuttering to prevent deadlock on termination. *)
Terminating == pc = "Done" /\ UNCHANGED vars

Next == Loop \/ Sub
           \/ Terminating

Spec == Init /\ [][Next]_vars

Termination == <>(pc = "Done")

\* END TRANSLATION
====
