using './aks-agc-deploy.bicep'

param environmentName = 'grpcdt'
param location = 'swedencentral'
param resourceGroupName = 'rg-grpcdt-aks'
param nodeResourceGroupName = 'rg-grpcdt-aks-nodes'
param nodeVmSize = 'Standard_D2ds_v5'
param deployerObjectId = readEnvironmentVariable('AZURE_DEPLOYER_OBJECT_ID')
param testVmSshPublicKey = readEnvironmentVariable('AZURE_TEST_VM_SSH_PUBLIC_KEY')

