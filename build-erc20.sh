balls src/ERC20/Metadata.balls -d --output-path src/ERC20/Metadata.huff
balls src/ERC20/Approve-Allowance.balls -d --output-path src/ERC20/Approve-Allowance.huff 
balls src/ERC20/Transfers.balls -d --output-path src/ERC20/Transfers.huff
balls src/ERC20/Mint-Burn.balls -d --output-path src/ERC20/Mint-Burn.huff

cat src/ERC20/template.huff           > src/ERC20/main.huff
echo "\n"                            >> src/ERC20/main.huff
cat src/ERC20/Metadata.huff          >> src/ERC20/main.huff
echo "\n"                            >> src/ERC20/main.huff
cat src/ERC20/Approve-Allowance.huff >> src/ERC20/main.huff
echo "\n"                            >> src/ERC20/main.huff
cat src/ERC20/Transfers.huff         >> src/ERC20/main.huff
echo "\n"                            >> src/ERC20/main.huff
cat src/ERC20/Mint-Burn.huff         >> src/ERC20/main.huff


perl -pi -e "s/\[_APPROVAL_EVENT_SIGNATURE\]/__EVENT_HASH(Approval)/g" src/ERC20/main.huff
perl -pi -e "s/\[_TRANSFER_EVENT_SIGNATURE\]/__EVENT_HASH(Transfer)/g" src/ERC20/main.huff
perl -pi -e "s/\/\/ balls-insert-start/ /g" src/ERC20/main.huff
perl -pi -e "s/\/\/ balls-insert-end/ /g" src/ERC20/main.huff


# sanity check
hnc -e cancun -b src/mocks/TokenMock.huff
