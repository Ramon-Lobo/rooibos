function Logic_grade(score as integer) as string
    if score >= 90 then
        return "a"
    else if score >= 80 then
        return "b"
    else if score >= 70 then
        return "c"
    else if score >= 60 then
        return "d"
    end if
    return "f"
end function

function Logic_sign(n as integer) as integer
    if n > 0 then return 1
    if n < 0 then return -1
    return 0
end function

function Logic_sum(n as integer) as integer
    total = 0
    for i = 1 to n
        if i mod 2 = 0 then
            total = total + i
        else
            total = total - 1
        end if
    end for
    return total
end function

function Logic_neverCalled() as integer
    x = 1
    if x = 1 then
        x = 2
    end if
    return x
end function

function Logic_count(items as object) as integer
    n = 0
    for each item in items
        if item <> invalid then
            n++
        end if
    end for
    return n
end function
