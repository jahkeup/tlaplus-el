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
\* END TRANSLATION
====
