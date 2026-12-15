#!/bin/bash
testconn() { # 사용법: testconn <출발 Deployment> "<목적지> <포트>"
  local r
  r=$(kubectl exec deploy/$1 -n shop -- sh -c "nc -z -w 3 $2 && echo OPEN || echo BLOCKED" 2>/dev/null | tail -1)
  printf "%-10s → %-18s : %s\n" "$1" "$2" "$r"
}
testall() {
  testconn frontend "redis 6379"
  testconn frontend "backend 9898"
  testconn backend "redis 6379"
  testconn backend "frontend 80"
}
testall
